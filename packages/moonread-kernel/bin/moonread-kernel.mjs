#!/usr/bin/env node
import { report } from "../index.mjs";

const args = process.argv.slice(2);
if (args.length === 0) {
  console.error("usage: moonread-kernel <book.epub> [--crater]");
  process.exit(2);
}
let book = "";
let backend = "null";
for (const a of args) {
  if (a === "--crater") backend = "crater";
  else book = a;
}
try {
  process.stdout.write(JSON.stringify(report(book, { backend })) + "\n");
} catch (e) {
  console.error("moonread-kernel: " + e.message);
  process.exit(1);
}
