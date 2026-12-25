"""Sends the Windows installer to Foorsa's download space, from where every laptop updates itself.

usage: publish_desktop_download.py <folder with Foorsa-Setup-<version>.exe>

Foorsa (foorsa-reward, server/routes/app-release.routes.ts) checks that this run's GitHub identity token names
desktop-release.yml on main of this repository, takes the file, reads it back, and only then points
https://home.foorsa.ma/downloads/desktop/latest.json at it. desktop/src/updater.js in every installed Foorsa and the page
at https://home.foorsa.ma/desktop read that file. No secret is stored on either side.
"""
import hashlib
import json
from pathlib import Path
import sys
import urllib.error
import urllib.request

from publish_direct_download import FOORSA, MAX_BYTES, MIN_BYTES, foorsa, github_identity


def describe(path):
    data = path.read_bytes()
    if not MIN_BYTES <= len(data) <= MAX_BYTES:
        raise SystemExit(f'The installer is {len(data)} bytes, outside {MIN_BYTES} to {MAX_BYTES}')
    if data[:2] != b'MZ':
        raise SystemExit('The installer is not a Windows program')
    return data, hashlib.sha256(data).hexdigest()


def main():
    version = json.loads(Path('desktop/package.json').read_text())['version']
    data, sha256 = describe(Path(sys.argv[1]) / f'Foorsa-Setup-{version}.exe')
    print(f'Foorsa {version}: {len(data)} bytes, sha256 {sha256}')
    release = {'version': version, 'sha256': sha256, 'sizeBytes': len(data)}
    place = foorsa('/api/internal/app-release/desktop/upload-url', release, github_identity())
    if place.get('already'):
        print(f'The laptops are offered {place["latest"]["version"]} already: nothing to do')
        return
    if not place['signedUrl'].startswith('https://') or '.supabase.co/' not in place['signedUrl']:
        raise SystemExit('Foorsa did not hand out a storage upload address')
    request = urllib.request.Request(place['signedUrl'], data=data, method='PUT', headers={
        'Content-Type': 'application/vnd.microsoft.portable-executable', 'x-upsert': 'true'})
    try:
        with urllib.request.urlopen(request, timeout=900) as response:
            response.read()
    except urllib.error.HTTPError as error:
        raise SystemExit(f'Storage answered {error.code}: {error.read()[:300].decode(errors="replace")}')
    # A fresh token: the first may be minutes old by now.
    published = foorsa('/api/internal/app-release/desktop/publish', release, github_identity())
    if not published.get('published'):
        raise SystemExit(f'Foorsa kept another version: {published.get("latest")}')
    print(f'Published: {FOORSA}/desktop ({published["latest"]["win"]["url"]})')


if __name__ == '__main__':
    main()
