#!/usr/bin/env node
'use strict';

const fs = require('node:fs');
const { execFileSync } = require('node:child_process');

let raw = '';
try {
  raw = fs.readFileSync(0, 'utf8');
} catch {
  process.exit(0);
}
if (!raw.trim()) process.exit(0);

let d;
try {
  d = JSON.parse(raw);
} catch {
  process.exit(0);
}
if (!d || typeof d !== 'object') process.exit(0);

const model = String(d?.model?.display_name ?? '');
const effort = String(d?.effort?.level ?? '');
const cwd = String(d?.workspace?.current_dir ?? '');
const pct = Math.floor(Number(d?.context_window?.used_percentage ?? 0) || 0);
const tok = Math.floor(Number(d?.context_window?.total_input_tokens ?? 0) || 0);
const size = Math.floor(Number(d?.context_window?.context_window_size ?? 0) || 0);
const cost = Number(d?.cost?.total_cost_usd ?? 0) || 0;
const ms = Math.floor(Number(d?.cost?.total_duration_ms ?? 0) || 0);
const p5Raw = d?.rate_limits?.five_hour?.used_percentage;
const p7Raw = d?.rate_limits?.seven_day?.used_percentage;
const p5 = p5Raw == null ? null : Math.round(Number(p5Raw));
const p7 = p7Raw == null ? null : Math.round(Number(p7Raw));

const E = '\x1b';
const R = `${E}[0m`;
const SEP = ` ${E}[38;5;238m│${R} `;

let line = `${E}[1;38;5;141m󰫢 ${model}${R}`;
if (effort) line += ` ${E}[38;5;221m ${effort}${R}`;

const trimmedCwd = cwd.length > 1 ? cwd.replace(/[\\/]+$/, '') : cwd;
const dir = trimmedCwd.split(/[\\/]/).pop() || '';
line += `${SEP}${E}[38;5;75m ${dir}${R}`;

let branch = '';
let staged = 0;
let modified = 0;
let untracked = 0;
if (cwd && !/^\/mnt\/[a-zA-Z](\/|$)/.test(cwd)) {
  try {
    const out = execFileSync('git', ['--no-optional-locks', '-C', cwd, 'status', '--porcelain=v1', '-b'], {
      encoding: 'utf8',
      stdio: ['ignore', 'pipe', 'ignore'],
      timeout: 3000,
      windowsHide: true,
    });
    const lines = out.split(/\r?\n/);
    if (lines.length > 0 && lines[0].startsWith('## ')) {
      let b = lines[0].slice(3);
      if (b === 'HEAD' || b.startsWith('HEAD (no branch)')) {
        branch = '';
      } else {
        if (b.startsWith('No commits yet on ')) b = b.slice(18);
        else if (b.startsWith('Initial commit on ')) b = b.slice(18);
        const dots = b.indexOf('...');
        if (dots >= 0) b = b.slice(0, dots);
        const sp = b.indexOf(' ');
        if (sp >= 0) b = b.slice(0, sp);
        branch = b;
      }
      if (branch) {
        for (let i = 1; i < lines.length; i++) {
          const l = lines[i];
          if (l.length < 2) continue;
          if (l[0] === '?') {
            untracked++;
            continue;
          }
          if (l[0] !== ' ') staged++;
          if (l[1] !== ' ') modified++;
        }
      }
    }
  } catch {}
}
if (branch) {
  let g = `${E}[38;5;114m ${branch}${R}`;
  if (staged) g += ` ${E}[38;5;114m●${staged}${R}`;
  if (modified) g += ` ${E}[38;5;221m~${modified}${R}`;
  if (untracked) g += ` ${E}[38;5;245m?${untracked}${R}`;
  line += `${SEP}${g}`;
}

const barColor = pct >= 85 ? '38;5;203' : pct >= 60 ? '38;5;221' : '38;5;114';
const width = 10;
const filled = Math.min(Math.max(0, Math.trunc((pct * width) / 100)), width);
const bar = '━'.repeat(filled) + `${E}[38;5;238m` + '─'.repeat(width - filled);

let win = 0;
if (pct > 0 && pct < 100 && tok > 0) {
  const lo = Math.trunc((tok * 200) / (2 * pct + 1));
  const hi = Math.trunc((tok * 200) / (2 * pct - 1));
  if (size >= lo && size <= hi) {
    win = size;
  } else {
    const first = Math.trunc((lo + 99999) / 100000);
    const last = Math.trunc(hi / 100000);
    if (first === last) win = first * 100000;
  }
}
let tokens = `${Math.trunc((tok + 500) / 1000)}k`;
if (win) tokens += `/${Math.trunc(win / 1000)}k`;
line += `${SEP}${E}[${barColor}m󰧑 ${bar}${R} ${E}[1m${pct}%${R} ${E}[38;5;245m(${tokens})${R}`;

line += `${SEP}${E}[38;5;221m$${cost.toFixed(2)}${R}`;

const totalMin = Math.trunc(ms / 60000);
const h = Math.trunc(totalMin / 60);
const m = totalMin % 60;
const dur = h > 0 ? `${h}h ${m}m` : `${m}m`;
line += `${SEP}${E}[38;5;245m󰔛 ${dur}${R}`;

const rlColor = (p) => (p >= 80 ? '38;5;203' : p >= 50 ? '38;5;221' : '38;5;114');
const rl = [];
if (p5 !== null && !Number.isNaN(p5)) rl.push(`${E}[38;5;245m5h${R}${E}[${rlColor(p5)}m${p5}%${R}`);
if (p7 !== null && !Number.isNaN(p7)) rl.push(`${E}[38;5;245m7d${R}${E}[${rlColor(p7)}m${p7}%${R}`);
if (rl.length > 0) {
  const dot = `${E}[38;5;238m·${R}`;
  line += `${SEP}${E}[38;5;245m󰊚${R} ${rl.join(dot)}`;
}

process.stdout.write(`${line}\n`);
