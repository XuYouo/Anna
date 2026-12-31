import { readFileSync, writeFileSync } from "node:fs";
import { pathToFileURL } from "node:url";

// Codex decides when to prepare a summary and where to apply it. Version
// and workspace limits are available only after the app-server handshake.
export function configureBackgroundCompaction(config, effective, userAgent) {
  const version = /\/(\d+)\.(\d+)\.\d+(-\S+)?/.exec(userAgent ?? "");
  const supportsThreshold = version && (Number(version[1]) > 0 ||
    Number(version[2]) > 163 || (Number(version[2]) === 163 && !version[3]));
  const limit = config.model_auto_compact_token_limit ?? effective?.model_auto_compact_token_limit;
  const feature = supportsThreshold && limit == null
    ? { enabled: true, model_async_compact_threshold_percent: 85 }
    : true;
  config.features = { ...config.features, async_compaction: feature };
  config.suppress_unstable_features_warning = true;
}

// Keep the adaptation local to the locked distribution. An upstream layout
// change must be checked before the bundle is published.
export function adaptCodex(source) {
  function insert(anchor, code) {
    if (source.split(anchor).length !== 2) {
      throw new Error("Recheck Codex ACP thread configuration after the adapter upgrade.");
    }
    source = source.replace(anchor, () => anchor + "\n    " + code);
  }
  insert("this.configPath = response?.codexHome ?? null;", "this.omniCodexUserAgent = response?.userAgent;");
  insert("const config2 = projects ? { ...mergedConfig, projects } : mergedConfig;",
    'if (process.env.OMNI_CODEX_BACKGROUND_COMPACTION === "1") (' +
    configureBackgroundCompaction.toString() + ")(config2, effectiveConfig.config, this.omniCodexUserAgent);");
  return source;
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
  const file = process.argv[2];
  writeFileSync(file, adaptCodex(readFileSync(file, "utf8")));
}
