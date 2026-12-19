"""Read GitHub data and write only numeric history and display labels."""
import concurrent.futures
import datetime as dt
import json
import sys
import hashlib
import os
from pathlib import Path
import re
import shutil
import subprocess
import time
from urllib.parse import quote, urlencode

HORIZON = 12 * 3600
CACHE = Path.home() / "Library/Application Support/MacLoadBar/metrics.json"


def api(path):
    gh = shutil.which("gh", path="/opt/homebrew/bin:/usr/local/bin:" + os.environ.get("PATH", ""))
    if not gh:
        raise RuntimeError("GitHub CLI (gh) が必要です")
    return json.loads(subprocess.check_output([gh, "api", "--hostname", "github.com", path], timeout=30))


def stamp(s):
    return int(dt.datetime.fromisoformat(s.replace("Z", "+00:00")).timestamp())


def bins(events, now):
    values = [0] * 12
    for t, n in events:
        age = (now - t) // 3600
        if 0 <= age < len(values):
            values[11 - age] += n
    return values


WINDOWS = (3600, 86400, 604800, 2592000)


def periods(events, now, oldest=None):
    return [None if oldest is not None and oldest > now-span else
            sum(n for t,n in events if now-span < t <= now) for span in WINDOWS]


def pull_requests(repo, branch, now, filters):
    query = f'repo:{repo} is:pr base:"{branch}" '

    def search(filters, n, page=1):
        params = urlencode(dict(q=query + filters, per_page=n, page=page))
        result = api("search/issues?" + params)
        if result["incomplete_results"]:
            raise ValueError("検索結果が不完全です")
        return result

    waiting = search(filters, 1)["total_count"]
    since = dt.datetime.fromtimestamp(now - HORIZON, dt.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
    merged = {}
    for page in range(1, 11):
        result = search("is:merged merged:>=" + since, 100, page)
        for item in result["items"]:
            merged[item["number"]] = stamp(item["pull_request"]["merged_at"])
        if page * 100 >= result["total_count"]:
            break
    else:
        raise ValueError("GitHub検索上限を超えました")
    events = [(t, 1) for t in merged.values()]
    counts = [periods(events, now)[0]]
    for duration in WINDOWS[1:]:
        start = dt.datetime.fromtimestamp(now-duration, dt.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
        counts.append(search("is:merged merged:>" + start, 1)["total_count"])
    return waiting, events, counts


def validate(items):
    if not isinstance(items, list) or not items:
        raise ValueError("登録先を1件以上指定してください")
    names = set()
    for p in items:
        if not isinstance(p, dict) or set(p) - {"repo","branch","name","label","include_drafts","release","collector"}:
            raise ValueError("設定項目を確認してください")
        if p.get("collector") and sum(bool(x.get("collector")) for x in items)>1:
            raise ValueError("独自集計は1件までです")
        if not p.get("collector") and not re.fullmatch(r"[\w.-]+/[\w.-]+", p.get("repo","")):
            raise ValueError("owner/repo を指定してください")
        name = p.get("name", p.get("repo",""))
        if not name or name in names:
            raise ValueError("表示名を一意にしてください")
        names.add(name)
        rule = p.get("release", {})
        kind = rule.get("type","releases")
        fields = {"releases":["tag","include_prereleases"], "workflow":["workflow","job","title","event"],
                  "deployment":["environment"], "file":["path"], "none":[]}
        if kind not in fields or set(rule) - set(fields[kind]) - {"type"}:
            raise ValueError("リリース条件を確認してください")
        if kind in ("workflow","deployment","file") and not rule.get(fields[kind][0]):
            raise ValueError("リリース条件が不足しています")
        for field in ("title","job","tag"):
            if field in rule:
                re.compile(rule[field])
    return items


def records_for(repo, branch, rule, now, links):
    web = "https://github.com/" + repo
    prefix = "repos/" + repo + "/"
    kind = rule.get("type","releases")
    records = []
    if kind == "none":
        links.pop("release",None)
        return records
    if kind == "workflow":
        workflow = quote(rule["workflow"], safe="")
        links["release"] = web + "/actions/workflows/" + workflow
        args = dict(branch=branch, per_page=100)
        if rule.get("event"):
            args["event"] = rule["event"]
        runs = api(prefix+"actions/workflows/"+workflow+"/runs?"+urlencode(args))["workflow_runs"]
        if len(runs)==100:
            links["coverage"] = stamp(runs[-1]["created_at"])
        for run in runs:
            match = re.search(rule.get("title",""), run.get("display_title",""))
            if not match:
                continue
            if run.get("conclusion") != "success":
                if "state" in links or run["status"] in ("completed", "cancelled") and run.get("conclusion") != "failure":
                    continue
                jobs = api(prefix+f'actions/runs/{run["id"]}/jobs?per_page=100')["jobs"]
                candidates = [j for j in jobs if re.search(rule.get("job",""),j["name"])]
                if rule.get("job") and not candidates:
                    continue
                current = next((j for j in candidates if j["status"]=="in_progress"),None)
                failed = next((j for j in candidates if j["conclusion"]=="failure"),None)
                if not current and not failed and candidates and all(j["status"]=="completed" for j in candidates):
                    continue
                links["job"] = web+"/actions/runs/"+str(run["id"])
                if current or failed:
                    links["job"] += "/job/"+str((current or failed)["id"])
                links["state"] = ("実行中 · "+current["name"] if current else
                                  "失敗 · "+failed["name"] if failed else "ジョブ待ち")
                continue
            sha = run["head_sha"]
            if "sha" in match.groupdict():
                sha = match["sha"]
                if not re.fullmatch("[a-fA-F0-9]{40}", sha or ""):
                    continue
            if rule.get("job"):
                jobs = api(prefix+f'actions/runs/{run["id"]}/jobs?per_page=100')["jobs"]
                if not any(j["conclusion"]=="success" and re.search(rule["job"],j["name"]) for j in jobs):
                    continue
            links.setdefault("state","リリース成功")
            t = stamp(run["updated_at"])
            records.append((t,sha,web+"/actions/runs/"+str(run["id"])))
            if t < now-WINDOWS[-1]:
                break
    elif kind == "deployment":
        env = rule["environment"]
        links["release"] = web+"/deployments/"+quote(env,safe="")
        deployments = api(prefix+"deployments?"+urlencode(dict(environment=env,per_page=100)))
        if len(deployments)==100:
            links["coverage"] = stamp(deployments[-1]["created_at"])
        for dep in deployments:
            statuses = api(prefix+f'deployments/{dep["id"]}/statuses?per_page=100')
            if statuses and "state" not in links:
                state = statuses[0]
                labels = {"in_progress":"リリース中","queued":"リリース待ち","pending":"リリース待ち",
                          "failure":"リリース失敗","error":"リリースエラー","success":"リリース成功"}
                if state["state"] in labels:
                    links["state"] = labels[state["state"]]
                    url = state.get("log_url") or ""
                    links["job"] = url if url.startswith(web+"/") else links["release"]
            successes = [s for s in statuses if s["state"]=="success"]
            if successes:
                state = successes[-1]
                t = stamp(state["created_at"])
                url = state.get("log_url") or ""
                records.append((t,dep["sha"],url if url.startswith(web+"/") else web+"/commit/"+dep["sha"]))
                if t < now-WINDOWS[-1]:
                    break
    elif kind == "file":
        for row in json.loads(Path(rule["path"]).expanduser().read_text()):
            if not re.fullmatch("[a-fA-F0-9]{40}",row["sha"]):
                raise ValueError("コミットIDが不正です")
            records.append((stamp(row["time"]),row["sha"],web+"/commit/"+row["sha"]))
    else:
        links["release"] = web+"/releases"
        releases_list = api(prefix+"releases?per_page=100")
        if len(releases_list)==100:
            links["coverage"] = stamp(releases_list[-1]["created_at"])
        for r in releases_list:
            if r["draft"] or (r["prerelease"] and not rule.get("include_prereleases")) or not r["published_at"]:
                continue
            tag = r["tag_name"]
            if re.search(rule.get("tag",""),tag):
                records.append((stamp(r["published_at"]),tag,web+"/releases/tag/"+quote(tag,safe="")))
    return sorted(records, key=lambda r:-r[0])


def releases(repo, branch, rule, now, links=None):
    if links is None:
        links = {}
    records = records_for(repo,branch,rule,now,links)
    links["counts"] = periods([(t,1) for t,_,_ in records],now,links.pop("coverage",None))
    if rule.get("type")=="none":
        links["counts"] = [None]*4
    if not records:
        return -1, [], 0
    links["release"] = records[0][2]
    def ahead(a,b,key):
        pair = quote(a,safe="")+"..."+quote(b,safe="")
        links[key] = "https://github.com/"+repo+"/compare/"+pair
        return 0 if a==b else api(f"repos/{repo}/compare/{pair}?per_page=1")["ahead_by"]
    done = []
    for (t,new,url),(_,old,_) in zip(records,records[1:]):
        if t <= now-HORIZON:
            break
        slot = "r"+str(11-(now-t)//3600)
        done.append((t,ahead(old,new,slot+"diff")))
        links.setdefault(slot,url)
    return ahead(records[0][1],branch,"diff"),done,records[0][0]


def measure(profile, previous, now):
    if profile.get("collector"):
        script = Path(__file__).with_name("collector.py")
        subprocess.run([sys.executable,"-B",str(script)],check=True,timeout=180)
        return json.loads(CACHE.read_text())
    repo = profile["repo"]
    branch = profile.get("branch") or api("repos/"+repo)["default_branch"]
    filters = "is:open"
    if not profile.get("include_drafts"):
        filters += " draft:false"
    if profile.get("label"):
        filters += ' label:"'+profile["label"]+'"'
    web = "https://github.com/"+repo
    def pulls(query):
        return web+"/pulls?"+urlencode({"q":'is:pr base:"'+branch+'" '+query})
    links = {"merge":pulls(filters),"merged":pulls("is:merged sort:updated-desc"),"release":web+"/releases"}
    with concurrent.futures.ThreadPoolExecutor(2) as pool:
        prs = pool.submit(pull_requests,repo,branch,now,filters)
        rw,done,prod = releases(repo,branch,profile.get("release",{}),now,links)
        mw,merged,counts = prs.result()
    for i in range(12):
        start = now-(12-i)*3600
        times = [dt.datetime.fromtimestamp(t,dt.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ") for t in (start+1,start+3600)]
        links["m"+str(i)] = pulls("is:merged merged:"+"..".join(times))
    samples = [s for s in previous.get("samples",[]) if 0 < now-s[0] <= HORIZON]+[[now,mw,rw]]
    state = links.pop("state",None)
    return dict(periods=[counts,links.pop("counts")],status=state,title=profile.get("name",repo),releaseLabel="リリース",links=links,
                time=now,samples=samples,active=[0,0],held=0,deploying=bool(state and state.startswith(("実行中","リリース中"))),
                prod=prod,completed=[bins(merged,now),bins(done,now)])


def update(settings, cache):
    previous = {r["key"]:r.get("data") for r in json.loads(cache.read_text())} if cache.exists() else {}
    now = int(time.time())
    def one(p):
        key = hashlib.sha256(json.dumps(p,sort_keys=True).encode()).hexdigest()
        data = previous.get(key)
        failed = False
        try:
            data = measure(p,data or {},now)
        except Exception as exc:
            print(p.get("name",p.get("repo")),type(exc).__name__,file=sys.stderr)
            failed = True
        return dict(key=key,name=p.get("name",p.get("repo")),data=data,failed=failed)
    with concurrent.futures.ThreadPoolExecutor(3) as pool:
        rows = list(pool.map(one,validate(settings)))
    cache.parent.mkdir(parents=True,exist_ok=True)
    tmp = cache.with_suffix(".tmp")
    tmp.write_text(json.dumps(rows))
    tmp.replace(cache)
    return rows


if __name__ == "__main__":
    os.umask(0o077)
    if len(sys.argv)>1:
        args = sys.argv[1:]
        if args[0] == "--config":
            settings = json.loads(Path(args[1]).read_text())
        elif args[0] == "--collector":
            settings = [{"name":"ローカル","collector":True}]
        elif len(args)==2 and "/" not in args[1]:
            settings = [{"repo":args[0],"release":{"type":"workflow","workflow":args[1]}}]
        else:
            settings = [{"repo":repo} for repo in args]
        print(json.dumps(validate(settings),ensure_ascii=False,indent=2))
    else:
        update(json.loads(CACHE.with_name("settings.json").read_text()),CACHE.with_name("profiles.json"))
