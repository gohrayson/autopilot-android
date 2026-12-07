#!/usr/bin/env node
// SPDX-License-Identifier: GPL-3.0-or-later
'use strict';

// No git/patch/build subprocesses. Every input is pinned before any write. Hunks
// use exact line positions in exact SHA-256 preimages, never fuzzy replacements.
const fs = require('node:fs');
const path = require('node:path');
const crypto = require('node:crypto');

const digest = value => crypto.createHash('sha256').update(value).digest('hex');
const manifest = JSON.parse(fs.readFileSync(path.join(__dirname, 'mihomo-patch.json'), 'utf8'));
const fail = message => { throw new Error(message); };
function inside(root, relative) {
  if (typeof relative !== 'string' || relative.includes('\\') || relative.split('/').some(part => !part || part === '.' || part === '..')) fail('invalid manifest path');
  const target = path.resolve(root, relative);
  if (!target.startsWith(root + path.sep)) fail('path escaped source root');
  let current = root;
  for (const part of relative.split('/')) {
    current = path.join(current, part);
    if (fs.existsSync(current) && fs.lstatSync(current).isSymbolicLink()) fail('symlink source/output is not supported');
  }
  return target;
}
function gitHead(root) {
  let directory = path.join(root, '.git');
  if (!fs.existsSync(directory)) return null; // Commit archives are pinned by the file digests below.
  if (fs.statSync(directory).isFile()) {
    const match = /^gitdir: (.+)\s*$/.exec(fs.readFileSync(directory, 'utf8'));
    if (!match) fail('unreadable git worktree marker');
    directory = path.resolve(root, match[1]);
  }
  const head = fs.readFileSync(path.join(directory, 'HEAD'), 'utf8').trim();
  if (/^[a-f0-9]{40}$/.test(head)) return head;
  const match = /^ref: (refs\/[a-zA-Z0-9_./-]+)$/.exec(head);
  if (!match) fail('unreadable git HEAD');
  const shared = fs.existsSync(path.join(directory, 'commondir')) ? path.resolve(directory, fs.readFileSync(path.join(directory, 'commondir'), 'utf8').trim()) : directory;
  for (const base of [...new Set([directory, shared])]) {
    const loose = path.join(base, match[1]);
    if (fs.existsSync(loose)) return fs.readFileSync(loose, 'utf8').trim();
    const packed = path.join(base, 'packed-refs');
    if (fs.existsSync(packed)) {
      for (const line of fs.readFileSync(packed, 'utf8').split('\n')) {
        const fields = line.split(' ');
        if (fields.length === 2 && fields[1] === match[1]) return fields[0];
      }
    }
  }
  fail('could not resolve git HEAD');
}
function patchFile(bytes, source) {
  if (digest(bytes) !== source.sha256) fail(`source pin mismatch: ${source.path}`);
  if (!source.hunks.length) return null;
  const lines = bytes.toString('utf8').split('\n');
  let previous = lines.length + 1;
  for (const hunk of [...source.hunks].sort((a, b) => b.startLine - a.startLine)) {
    const start = hunk.startLine - 1;
    if (!Number.isSafeInteger(start) || start < 0 || start + hunk.remove.length > previous) fail('overlapping or invalid exact hunk');
    if (JSON.stringify(lines.slice(start, start + hunk.remove.length)) !== JSON.stringify(hunk.remove)) fail(`hunk preimage mismatch: ${source.path}:${hunk.startLine}`);
    lines.splice(start, hunk.remove.length, ...hunk.insert);
    previous = start;
  }
  const result = Buffer.from(lines.join('\n'), 'utf8');
  if (digest(result) !== source.patchedSha256) fail(`patched digest mismatch: ${source.path}`);
  return result;
}
function main() {
  if (process.argv.length !== 3) fail('usage: node android/native/apply-mihomo-patch.cjs <upstreamdir>');
  const root = fs.realpathSync(path.resolve(process.argv[2]));
  const head = gitHead(root);
  if (head && head !== manifest.upstream.commit) fail('upstream git commit differs from the pinned source');
  const writes = [];
  for (const source of manifest.sources) {
    const target = inside(root, source.path);
    const result = patchFile(fs.readFileSync(target), source);
    if (result) writes.push({target, bytes: result});
  }
  for (const overlay of manifest.overlay) {
    const input = inside(path.join(__dirname, 'mihomo-overlay'), overlay.path);
    const bytes = fs.readFileSync(input);
    if (digest(bytes) !== overlay.sha256) fail(`overlay digest mismatch: ${overlay.path}`);
    const target = inside(root, overlay.path);
    if (fs.existsSync(target)) fail(`overlay output already exists: ${overlay.path}`);
    writes.push({target, bytes});
  }
  // Source/config mismatches above fail without changing the checkout.
  const staged = [];
  try {
    for (const write of writes) {
      fs.mkdirSync(path.dirname(write.target), {recursive: true});
      const temporary = write.target + `.autopilot-fragment-${process.pid}.tmp`;
      fs.writeFileSync(temporary, write.bytes, {flag: 'wx'});
      staged.push({...write, temporary});
    }
    for (const write of staged) fs.renameSync(write.temporary, write.target);
  } finally {
    for (const write of staged) if (fs.existsSync(write.temporary)) fs.unlinkSync(write.temporary);
  }
  process.stdout.write(`AUTOPILOT_NATIVE_PATCH_APPLIED version=${manifest.version} upstream=${manifest.upstream.commit}\n`);
}
try { main(); } catch (error) { process.stderr.write(`AUTOPILOT_NATIVE_PATCH_REJECTED ${error.message}\n`); process.exitCode = 1; }
