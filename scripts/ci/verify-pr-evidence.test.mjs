import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import {
  validatePrBody,
  validateDiff,
  validateTestReport,
  runCli,
} from './verify-pr-evidence.mjs';

test('validatePrBody passes with valid verification evidence and Part of reference', () => {
  const body = `## Summary\nPart of #1 (R21-F01)\n\n## Verification Evidence\n- 0 failed, 0 offenses\n- PR_EVIDENCE_PASSED\n`;
  assert.deepEqual(validatePrBody(body), []);
});

test('validatePrBody fails when auto-closing master tracker #1 or #2', () => {
  const body = `## Summary\nCloses #1\n\n## Verification Evidence\n- PR_EVIDENCE_PASSED\n`;
  const errs = validatePrBody(body);
  assert.ok(errs.some((e) => e.includes('auto-close master tracker')));
});

test('validateDiff passes on clean production Ruby diff', () => {
  const diff = [
    '+++ b/lib/chartwebprem/sample.rb',
    '+OpenSSL::HMAC.hexdigest("SHA256", secret, payload)',
  ].join('\n');
  assert.deepEqual(validateDiff(diff), []);
});

test('validateDiff rejects spoofable headers, MD5/FNV-1a, hardcoded secret fallback, and skipped tests', () => {
  const diff = [
    '+++ b/app/controllers/api/v2/chartwebprem/sample_controller.rb',
    '+tenant = request.headers["x-tenant-id"]',
    '+hash = Digest::MD5.hexdigest(payload)',
    '+secret = ENV.fetch("CHARTWEBPREM_SIGNING_SECRET", "dev-fallback")',
    '+++ b/spec/lib/chartwebprem/sample_spec.rb',
    '+xit "skips security check" do',
  ].join('\n');
  const errs = validateDiff(diff);
  assert.equal(errs.length, 4);
  assert.ok(errs.some((e) => e.includes('SPOOFABLE_IDENTITY_HEADER')));
  assert.ok(errs.some((e) => e.includes('WEAK_HASH_ALGORITHM')));
  assert.ok(errs.some((e) => e.includes('HARDCODED_SIGNING_SECRET_FALLBACK')));
  assert.ok(errs.some((e) => e.includes('SKIPPED_TEST')));
});

test('validateTestReport passes on 100% green RSpec JSON report', () => {
  const report = JSON.stringify({
    summary: { example_count: 14, failure_count: 0, pending_count: 0, errors_outside_of_examples_count: 0 },
  });
  assert.deepEqual(validateTestReport(report), []);
});

test('validateTestReport fails on failures, pending/skipped tests, or zero tests', () => {
  assert.ok(
    validateTestReport({ summary: { example_count: 10, failure_count: 1, pending_count: 0 } }).some((e) =>
      e.includes('failed')
    )
  );
  assert.ok(
    validateTestReport({ summary: { example_count: 10, failure_count: 0, pending_count: 2 } }).some((e) =>
      e.includes('pending/skipped')
    )
  );
  assert.ok(
    validateTestReport({ summary: { example_count: 0, failure_count: 0, pending_count: 0 } }).some((e) =>
      e.includes('0 examples')
    )
  );
});

test('runCli fails closed with missing args and passes with valid files', () => {
  assert.equal(runCli([]).ok, false);

  const tmpDir = fs.mkdtempSync(path.join(os.tmpdir(), 'cw-pr-evidence-'));
  const reportPath = path.join(tmpDir, 'report.json');
  const diffPath = path.join(tmpDir, 'changes.diff');
  const bodyPath = path.join(tmpDir, 'pr.md');
  fs.writeFileSync(
    reportPath,
    JSON.stringify({ summary: { example_count: 5, failure_count: 0, pending_count: 0 } })
  );
  fs.writeFileSync(diffPath, '+++ b/lib/chartwebprem/ok.rb\n+Digest::SHA256.hexdigest("ok")\n');
  fs.writeFileSync(bodyPath, '## Summary\nPart of #1\n## Verification Evidence\nPR_EVIDENCE_PASSED\n');

  const res = runCli(['--pr-body', bodyPath, '--diff', diffPath, '--test-report', reportPath]);
  assert.equal(res.ok, true);
  fs.rmSync(tmpDir, { recursive: true, force: true });
});

test('rejects malformed and contradictory evidence even with a positive total', () => {
  for (const report of [
    { total: 1 },
    { total: 2, passed: 1, failed: 0, skipped: 0 },
    { summary: { example_count: 1, failure_count: 'unknown', pending_count: 0 } },
    { summary: { example_count: 1, failure_count: -1, pending_count: 0 } },
    { summary: { example_count: 1, failure_count: 0, pending_count: 0 }, examples: [] },
  ]) {
    assert.ok(validateTestReport(report).length);
  }
  assert.ok(validateDiff('  ').length);
  assert.ok(validatePrBody('## Verification Evidence\nPR_EVIDENCE_PASSED\nResolves #2').length);
  assert.deepEqual(validateTestReport({ passed: 3, failed: 0, skipped: 0 }), []);
});
