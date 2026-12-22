#!/usr/bin/env node
import fs from 'node:fs';
import path from 'node:path';
import process from 'node:process';
import { pathToFileURL } from 'node:url';

const FORBIDDEN_DIFF_PATTERNS = [
  {
    id: 'SPOOFABLE_IDENTITY_HEADER',
    regex: /^\+.*['"`](?:x-tenant-id|x-actor-id|x-actor-roles|x-actor-permissions)['"`]/i,
    allowedPathRegex: /(?:_spec\.rb|\.test\.mjs|verify-pr-evidence|auth_guard\.rb|\.md$)/,
    message: 'Spoofable identity/role header referenced in production code outside AuthGuard/tests',
  },
  {
    id: 'WEAK_HASH_ALGORITHM',
    regex: /^\+.*(?:Digest::MD5|OpenSSL::Digest::MD5|\bfnv1a\b|\bfnv_1a\b)/i,
    allowedPathRegex: /(?:verify-pr-evidence|docs\/engineering\/)/,
    message: 'Non-cryptographic or weak hash (MD5/FNV-1a) is forbidden',
  },
  {
    id: 'HARDCODED_SIGNING_SECRET_FALLBACK',
    regex: /^\+.*ENV\.fetch\(\s*['"]CHARTWEBPREM_SIGNING_SECRET['"]\s*,/,
    allowedPathRegex: /(?:_spec\.rb|\.test\.mjs|verify-pr-evidence)/,
    message: 'Hardcoded fallback secret for CHARTWEBPREM_SIGNING_SECRET is forbidden',
  },
  {
    id: 'SKIPPED_TEST',
    regex: /^\+.*\b(?:xit|xdescribe|xcontext|skip\s*\(|pending\s*\()/,
    allowedPathRegex: /(?:verify-pr-evidence)/,
    message: 'Skipped or pending tests are forbidden',
  },
  {
    id: 'TRACKER_AUTO_CLOSE',
    regex: /^\+.*\b(?:Closes|Fixes)\s+#(?:1|2)\b/i,
    allowedPathRegex: /(?:verify-pr-evidence|\.md$)/,
    message: 'Never use Closes/Fixes on master tracker issues #1 or #2; use Part of #N',
  },
];

export function parseArgs(argv) {
  const args = {};
  for (let i = 0; i < argv.length; i += 1) {
    const token = argv[i];
    if (token === '--pr-body' && argv[i + 1]) {
      args.prBody = argv[++i];
    } else if (token === '--diff' && argv[i + 1]) {
      args.diff = argv[++i];
    } else if (token === '--test-report' && argv[i + 1]) {
      args.testReport = argv[++i];
    }
  }
  return args;
}

export function validatePrBody(bodyText) {
  const errors = [];
  if (!bodyText || bodyText.trim().length < 20) {
    errors.push('PR body is missing or too short');
    return errors;
  }
  if (/\b(?:Closes|Fixes)\s+#(?:1|2)\b/i.test(bodyText)) {
    errors.push('PR body must not auto-close master tracker #1 or #2 (use Part of #N)');
  }
  if (!/Verification Evidence/i.test(bodyText)) {
    errors.push('PR body must include a Verification Evidence section');
  }
  if (!/PR_EVIDENCE_PASSED|0 failed|0 offenses/i.test(bodyText)) {
    errors.push('PR body must state concrete passing verification results');
  }
  return errors;
}

export function validateDiff(diffText) {
  const errors = [];
  if (typeof diffText !== 'string') {
    errors.push('Diff content must be a string');
    return errors;
  }
  let currentFile = '';
  const lines = diffText.split(/\r?\n/);
  for (let idx = 0; idx < lines.length; idx += 1) {
    const line = lines[idx];
    if (line.startsWith('+++ b/')) {
      currentFile = line.slice(6).trim();
      continue;
    }
    if (!line.startsWith('+') || line.startsWith('+++')) {
      continue;
    }
    for (const rule of FORBIDDEN_DIFF_PATTERNS) {
      if (rule.allowedPathRegex && rule.allowedPathRegex.test(currentFile)) {
        continue;
      }
      if (rule.regex.test(line)) {
        errors.push(`[${rule.id}] ${currentFile || 'unknown'}:${idx + 1} - ${rule.message}`);
      }
    }
  }
  return errors;
}

export function validateTestReport(rawJson) {
  const errors = [];
  let report;
  try {
    report = typeof rawJson === 'string' ? JSON.parse(rawJson) : rawJson;
  } catch (err) {
    return [`Invalid JSON test report: ${err.message}`];
  }

  if (!report || typeof report !== 'object') {
    return ['Test report must be a JSON object'];
  }

  // Support RSpec JSON format ({ summary: { example_count, failure_count, pending_count }, examples: [...] })
  // and generic normalized format ({ passed, failed, skipped, total })
  if (report.summary && typeof report.summary === 'object') {
    const total = Number(report.summary.example_count ?? 0);
    const failed = Number(report.summary.failure_count ?? 0);
    const pending = Number(report.summary.pending_count ?? 0);
    const errorsOutside = Number(report.summary.errors_outside_of_examples_count ?? 0);

    if (!Number.isFinite(total) || total <= 0) {
      errors.push('RSpec test report has 0 examples executed');
    }
    if (failed > 0) {
      errors.push(`RSpec test report has ${failed} failed example(s)`);
    }
    if (pending > 0) {
      errors.push(`RSpec test report has ${pending} pending/skipped example(s)`);
    }
    if (errorsOutside > 0) {
      errors.push(`RSpec test report has ${errorsOutside} error(s) outside of examples`);
    }
    return errors;
  }

  const total = Number(report.total ?? (Number(report.passed ?? 0) + Number(report.failed ?? 0) + Number(report.skipped ?? 0)));
  const failed = Number(report.failed ?? 0);
  const skipped = Number(report.skipped ?? 0);
  if (!Number.isFinite(total) || total <= 0) {
    errors.push('Test report has 0 tests executed');
  }
  if (failed > 0) {
    errors.push(`Test report has ${failed} failed test(s)`);
  }
  if (skipped > 0) {
    errors.push(`Test report has ${skipped} skipped test(s)`);
  }
  return errors;
}

export function runCli(argv = process.argv.slice(2)) {
  const args = parseArgs(argv);
  const errors = [];

  if (!args.prBody && !args.diff && !args.testReport) {
    return {
      ok: false,
      errors: ['At least one of --pr-body, --diff, or --test-report is required'],
    };
  }

  if (args.prBody) {
    const content = fs.existsSync(args.prBody) ? fs.readFileSync(args.prBody, 'utf8') : '';
    if (!content) {
      errors.push(`PR body file not found or empty: ${args.prBody}`);
    } else {
      errors.push(...validatePrBody(content));
    }
  }

  if (args.diff) {
    if (!fs.existsSync(args.diff)) {
      errors.push(`Diff file not found: ${args.diff}`);
    } else {
      errors.push(...validateDiff(fs.readFileSync(args.diff, 'utf8')));
    }
  }

  if (args.testReport) {
    if (!fs.existsSync(args.testReport)) {
      errors.push(`Test report file not found: ${args.testReport}`);
    } else {
      errors.push(...validateTestReport(fs.readFileSync(args.testReport, 'utf8')));
    }
  }

  return { ok: errors.length === 0, errors };
}

const isMain = process.argv[1] && import.meta.url === pathToFileURL(path.resolve(process.argv[1])).href;
if (isMain) {
  const result = runCli();
  if (result.ok) {
    console.log('PR_EVIDENCE_PASSED');
    process.exit(0);
  } else {
    console.error('PR_EVIDENCE_FAILED');
    for (const err of result.errors) {
      console.error(` - ${err}`);
    }
    process.exit(1);
  }
}
