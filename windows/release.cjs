'use strict';
const fs = require('node:fs');
const path = require('node:path');
const { execFileSync } = require('node:child_process');
const deps = require('./dependencies.json');
const tag = `windows-v${deps.windowsVersion}`;
if (process.env.GITHUB_REF !== `refs/tags/${tag}`) throw new Error('Windows tag/version mismatch');
const zip = path.join('dist', `teleagent-ctyun-windows-x64-v${deps.windowsVersion}.zip`);
if (!fs.existsSync(zip)) throw new Error('Missing Windows ZIP');
execFileSync('gh', [
  'release', 'create', tag, zip, 'dist/SHA256SUMS.txt',
  '--repo', process.env.GITHUB_REPOSITORY,
  '--verify-tag', '--prerelease', '--latest=false',
  '--title', `Windows 后台服务版 v${deps.windowsVersion}`,
  '--notes-file', 'windows/RELEASE-NOTES.md',
], { stdio: 'inherit' });
