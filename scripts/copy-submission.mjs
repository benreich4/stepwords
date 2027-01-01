#!/usr/bin/env node
import fs from 'fs';
import path from 'path';
import { fileURLToPath } from 'url';

const __filename = fileURLToPath(import.meta.url);
const __dirname = path.dirname(__filename);
const publicDir = path.join(__dirname, '..', 'public');

const [url, optionalType] = process.argv.slice(2);

if (!url) {
  console.error('Usage: node copy-submission.mjs <url> [other]');
  console.error('  url: Submission URL (e.g., https://stepwords.xyz/submissions/submission-2025-12-10-16-59-03)');
  console.error('  other: Optional — pass "other" to publish as an Other puzzle; omit to auto-pick Main/Quick from final answer length');
  process.exit(1);
}

if (optionalType !== undefined && optionalType !== 'other') {
  console.error('Error: optional second argument must be "other" if provided');
  process.exit(1);
}

const dirMap = {
  main: 'puzzles',
  quick: 'quick',
  other: 'other',
};

function parseLocalISODate(iso) {
  const [y, m, d] = iso.split('-').map((v) => parseInt(v, 10));
  return new Date(y, m - 1, d);
}

function formatISODate(d) {
  const y = d.getFullYear();
  const m = String(d.getMonth() + 1).padStart(2, '0');
  const day = String(d.getDate()).padStart(2, '0');
  return `${y}-${m}-${day}`;
}

function addDaysISO(iso, days) {
  const d = parseLocalISODate(iso);
  d.setDate(d.getDate() + days);
  return formatISODate(d);
}

function readIndex(indexFile) {
  if (!fs.existsSync(indexFile)) return [];
  return JSON.parse(fs.readFileSync(indexFile, 'utf8'));
}

function getNextId(puzzleDir) {
  if (!fs.existsSync(puzzleDir)) {
    return '1';
  }
  const files = fs.readdirSync(puzzleDir)
    .filter(f => f.endsWith('.json') && f !== 'index.json')
    .map(f => {
      const id = f.replace('.json', '');
      const num = parseInt(id, 10);
      return isNaN(num) ? 0 : num;
    });

  if (files.length === 0) {
    return '1';
  }

  const maxId = Math.max(...files);
  return String(maxId + 1);
}

function getScheduleStartDate(index) {
  if (!index.length) {
    return new Date().toISOString().split('T')[0];
  }
  const dates = index.map(entry => entry.date).filter(Boolean);
  if (dates.length === 0) {
    return new Date().toISOString().split('T')[0];
  }
  const latestDate = dates.sort((a, b) => b.localeCompare(a))[0];
  return addDaysISO(latestDate, 1);
}

function getNextFittingDate(index, allowedWeekdays) {
  const taken = new Set(index.map((e) => e.date).filter(Boolean));
  let candidate = getScheduleStartDate(index);

  for (let i = 0; i < 800; i++) {
    const dow = parseLocalISODate(candidate).getDay();
    if (allowedWeekdays.includes(dow) && !taken.has(candidate)) {
      return candidate;
    }
    candidate = addDaysISO(candidate, 1);
  }
  throw new Error('Could not find a fitting date within ~2 years');
}

/** @returns {{ type: 'main' | 'quick', weekdays: number[] } | null } */
function scheduleFromFinalLength(len) {
  if (len === 7) return { type: 'quick', weekdays: [1, 2, 3, 4] };
  if (len === 8) return { type: 'quick', weekdays: [5, 6, 0] };
  if (len === 9) return { type: 'main', weekdays: [1, 2] };
  if (len === 10) return { type: 'main', weekdays: [3, 4] };
  if (len === 11) return { type: 'main', weekdays: [5, 6] };
  if (len >= 12) return { type: 'main', weekdays: [0] };
  return null;
}

function finalAnswerLength(submission) {
  const rows = submission.rows;
  const last = rows[rows.length - 1];
  return (last?.answer || '').length;
}

let submissionId = url.split('/').pop();
if (submissionId.endsWith('.json')) {
  submissionId = submissionId.slice(0, -5);
}
if (!submissionId.startsWith('submission-')) {
  console.error('Error: Invalid submission URL format. Expected URL ending with submission-YYYY-MM-DD-HH-MM-SS');
  process.exit(1);
}

const urlObj = new URL(url);
const apiUrl = `${urlObj.origin}/api/get-submission.php?id=${encodeURIComponent(submissionId)}`;

console.log(`Fetching submission from ${apiUrl}...`);
try {
  const response = await fetch(apiUrl);
  if (!response.ok) {
    throw new Error(`HTTP ${response.status}: ${response.statusText}`);
  }
  const submission = await response.json();

  if (!submission.rows || !Array.isArray(submission.rows)) {
    throw new Error('Invalid submission format: missing rows array');
  }

  if (!submission.author) {
    throw new Error('Invalid submission format: missing author');
  }

  let type;
  let date;
  let puzzleDir;
  let indexFile;

  if (optionalType === 'other') {
    type = 'other';
    puzzleDir = path.join(publicDir, dirMap.other);
    indexFile = path.join(puzzleDir, 'index.json');
    const index = readIndex(indexFile);
    date = getNextFittingDate(index, [0, 1, 2, 3, 4, 5, 6]);
  } else {
    const len = finalAnswerLength(submission);
    const schedule = scheduleFromFinalLength(len);
    if (!schedule) {
      throw new Error(
        `Final answer length is ${len}; expected 7–8 (Quick) or 9+ (Main) to auto-schedule. Pass "other" for Other puzzles.`
      );
    }
    type = schedule.type;
    puzzleDir = path.join(publicDir, dirMap[type]);
    indexFile = path.join(puzzleDir, 'index.json');
    const index = readIndex(indexFile);
    date = getNextFittingDate(index, schedule.weekdays);
    console.log(`Final answer length: ${len} → ${type} puzzle`);
  }

  const newId = getNextId(puzzleDir);
  const puzzleFile = path.join(puzzleDir, `${newId}.json`);

  console.log(`Next available ID: ${newId}`);
  console.log(`Scheduled date: ${date}`);

  const puzzle = {
    id: newId,
    rows: submission.rows.map(row => {
      const { answer, clue, breakdown } = row;
      const result = { answer, clue };

      if (breakdown && typeof clue === 'string') {
        const breakdownTight = String(breakdown).replace(/\s+/g, '');
        const hasParens = /\([0-9,\s]+\)\s*$/.test(clue);
        if (!hasParens) {
          result.clue = `${clue.trim()} (${breakdownTight})`;
        }
      }

      return result;
    })
  };

  if (submission.emoji) {
    puzzle.emoji = submission.emoji;
  }

  let index = readIndex(indexFile);

  const newEntry = {
    id: newId,
    author: submission.author,
    date: date
  };

  index.push(newEntry);
  index.sort((a, b) => {
    const dateCompare = a.date.localeCompare(b.date);
    if (dateCompare !== 0) return dateCompare;
    return parseInt(a.id) - parseInt(b.id);
  });

  console.log(`Writing puzzle to ${puzzleFile}...`);
  fs.writeFileSync(puzzleFile, JSON.stringify(puzzle, null, 2) + '\n');

  console.log(`Updating index at ${indexFile}...`);
  fs.writeFileSync(indexFile, JSON.stringify(index, null, 2) + '\n');

  console.log(`✓ Successfully copied submission as puzzle ${newId} (${type})`);
  console.log(`  Author: ${submission.author}`);
  console.log(`  Date: ${date}`);
  console.log(`  Rows: ${puzzle.rows.length}`);

} catch (error) {
  console.error(`Error: ${error.message}`);
  process.exit(1);
}