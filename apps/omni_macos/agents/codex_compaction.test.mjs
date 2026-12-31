import { test } from "node:test";
import assert from "node:assert/strict";
import { adaptCodex, configureBackgroundCompaction } from "./codex_compaction.mjs";

test("native background compaction uses the late threshold only with a compatible CLI and default limit", () => {
  for (const [version, customLimit, useThreshold] of [
    ["codex/0.162.0", false, false],
    ["codex/0.163.0-alpha.3", false, false],
    ["codex/0.163.0 (macOS)", false, true],
    ["codex/0.180.0", true, false],
    ["codex/0.180.0", false, true],
    ["codex/1.0.0", false, true],
    [undefined, false, false],
  ]) {
    const config = { features: { cwd_relative_turn_diffs: false } };
    configureBackgroundCompaction(config, customLimit ? { model_auto_compact_token_limit: 40000 } : {}, version);
    assert.deepEqual(config.features, {
      cwd_relative_turn_diffs: false,
      async_compaction: useThreshold ? { enabled: true, model_async_compact_threshold_percent: 85 } : true,
    });
    assert.equal(config.suppress_unstable_features_warning, true);
  }
});

test("a changed adapter layout requires review", () => {
  assert.throws(() => adaptCodex(""), /Recheck/);
});
