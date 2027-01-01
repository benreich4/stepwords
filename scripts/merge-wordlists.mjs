#!/usr/bin/env node
/**
 * Merge word lists for the Explore page (/public/wordList.txt).
 *
 * Priority (first source wins for duplicate words):
 *   1. XwiJeffChenList
 *   2. spreadthewordlist
 *   3. peter-broda gridtext (scores halved and rounded)
 *
 * Words are lowercased; spaces and non-letters are stripped before merge.
 * Only lengths MIN_WORD_LEN..MAX_WORD_LEN are kept.
 *
 * Usage:
 *   node scripts/merge-wordlists.mjs
 *   node scripts/merge-wordlists.mjs --out public/wordList.txt
 */

import fs from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";

const __dirname = path.dirname(fileURLToPath(import.meta.url));
const root = path.resolve(__dirname, "..");
const downloads = path.join(process.env.HOME || "", "Downloads");

/** @type {{ path: string, scoreMultiplier: number }[]} */
const DEFAULT_SOURCES = [
  { path: path.join(downloads, "XwiJeffChenList(2).txt"), scoreMultiplier: 1 },
  { path: path.join(downloads, "spreadthewordlist.txt"), scoreMultiplier: 1 },
  {
    path: path.join(downloads, "peter-broda-wordlist__gridtext__scored__july-25-2023(1).txt"),
    scoreMultiplier: 0.5,
  },
];

function parseArgs() {
  const args = process.argv.slice(2);
  let out = path.join(root, "public/wordList.txt");
  for (let i = 0; i < args.length; i++) {
    if (args[i] === "--out" && args[i + 1]) {
      out = path.resolve(args[++i]);
    }
  }
  return { out };
}

const MIN_WORD_LEN = 3;
const MAX_WORD_LEN = 15;

function normalizeWord(raw) {
  return (raw || "").toLowerCase().replace(/[^a-z]/g, "");
}

function isValidWordLength(word) {
  return word.length >= MIN_WORD_LEN && word.length <= MAX_WORD_LEN;
}

function parseLine(line, scoreMultiplier) {
  const trimmed = line.trim();
  if (!trimmed || trimmed.startsWith("#")) return null;
  const semi = trimmed.lastIndexOf(";");
  if (semi <= 0) return null;
  const word = normalizeWord(trimmed.slice(0, semi));
  const rawScore = parseFloat(trimmed.slice(semi + 1));
  if (!word || !Number.isFinite(rawScore) || !isValidWordLength(word)) return null;
  const score = Math.round(rawScore * scoreMultiplier);
  return { word, score };
}

/**
 * @param {{ path: string, scoreMultiplier: number }[]} sources
 */
function mergeSources(sources) {
  const scores = new Map();
  const stats = [];

  for (const { path: file, scoreMultiplier } of sources) {
    if (!fs.existsSync(file)) {
      console.error(`Missing source: ${file}`);
      process.exit(1);
    }
    const text = fs.readFileSync(file, "utf8");
    let added = 0;
    let skipped = 0;
    for (const line of text.split(/\r?\n/)) {
      const parsed = parseLine(line, scoreMultiplier);
      if (!parsed) continue;
      if (scores.has(parsed.word)) {
        skipped++;
        continue;
      }
      scores.set(parsed.word, parsed.score);
      added++;
    }
    stats.push({ file, added, skipped, total: scores.size });
  }

  return { scores, stats };
}

function main() {
  const { out } = parseArgs();
  const { scores, stats } = mergeSources(DEFAULT_SOURCES);

  const lines = [...scores.entries()]
    .sort(([a], [b]) => a.localeCompare(b))
    .map(([word, score]) => `${word};${score}`);

  fs.mkdirSync(path.dirname(out), { recursive: true });
  fs.writeFileSync(out, `${lines.join("\n")}\n`, "utf8");

  console.log("Merged word list written to:", out);
  console.log("Total unique words:", scores.size.toLocaleString());
  for (const s of stats) {
    console.log(
      `  ${path.basename(s.file)}: +${s.added.toLocaleString()} new (${s.skipped.toLocaleString()} dupes skipped) → ${s.total.toLocaleString()} total`,
    );
  }
}

main();