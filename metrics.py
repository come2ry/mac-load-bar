"""Read GitHub data and write only numeric history and display labels."""
import concurrent.futures
import datetime as dt
import json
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


def pull_requests(repo, branch, now):
    query = f'repo:{repo} is:pr base:"{branch}" '

    def search(filters, n, page=1):
        params = urlencode(dict(q=query + filters, per_page=n, page=page))
        result = api("search/issues?" + params)
        if result["incomplete_results"]:
            raise ValueError("検索結果が不完全です")
        return result

    waiting = search("is:open draft:false", 1)["total_count"]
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
    return waiting, [(t, 1) for t in merged.values()]


def releases(repo, branch, workflow, now):
    prefix = "repos/" + repo + "/"
    if workflow:
        path = "actions/workflows/" + quote(workflow, safe="") + "/runs?"
        params = urlencode(dict(branch=branch, status="success", per_page=100))
        runs = api(prefix + path + params)["workflow_runs"]
        records = [(stamp(r["updated_at"]), r["head_sha"]) for r in runs]
    else:
        tags = api(prefix + "releases?per_page=100")
        records = [(stamp(r["published_at"]), r["tag_name"]) for r in tags
                   if not r["draft"] and not r["prerelease"] and r["published_at"]]
    records.sort(reverse=True)
    if not records:
        return -1, [], 0

    def ahead(a, b):
        if a == b:
            return 0
        pair = quote(a, safe="") + "..." + quote(b, safe="")
        return api(prefix + "compare/" + pair + "?per_page=1")["ahead_by"]

    done = []
    for (t, new), (_, old) in zip(records, records[1:]):
        if t <= now - HORIZON:
            break
        done.append((t, ahead(old, new)))
    return ahead(records[0][1], branch), done, records[0][0]


def collect(repo, workflow, cache=CACHE):
    if not re.fullmatch(r"[\w.-]+/[\w.-]+", repo):
        raise ValueError("owner/repo を指定してください")
    now = int(time.time())
    branch = api("repos/" + repo)["default_branch"]
    with concurrent.futures.ThreadPoolExecutor(2) as pool:
        prs = pool.submit(pull_requests, repo, branch, now)
        rw, done, prod = releases(repo, branch, workflow, now)
        mw, merged = prs.result()
    previous = json.loads(cache.read_text()) if cache.exists() else {}
    source = [repo, workflow]
    samples = previous.get("samples", []) if previous.get("source") == source else []
    samples = [s for s in samples if 0 < now - s[0] <= HORIZON] + [[now, mw, rw]]
    result = dict(title=repo.split("/")[1], source=source, releaseLabel="リリース",
                  time=now, samples=samples, active=[0, 0], held=0, deploying=False,
                  prod=prod, completed=[bins(merged, now), bins(done, now)])
    cache.parent.mkdir(parents=True, exist_ok=True)
    temp = cache.with_suffix(".tmp")
    temp.write_text(json.dumps(result))
    temp.replace(cache)


if __name__ == "__main__":
    os.umask(0o077)
    settings = Path(__file__).with_name("settings.json")
    collect(*json.loads(settings.read_text()))
