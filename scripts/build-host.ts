// Bundles the headless agent host (src/host) into one Node ESM file the native
// app spawns: out/host/host.mjs. Native/optional deps stay external.
import { readFileSync } from "node:fs";
import { build } from "esbuild";

const { version } = JSON.parse(readFileSync("package.json", "utf8")) as { version: string };

async function main() {
  await build({
  entryPoints: ["src/host/index.ts"],
  outfile: "out/host/host.mjs",
  bundle: true,
  platform: "node",
  format: "esm",
  target: "node20",
  sourcemap: true,
  // Darwin-only native module, dynamic-imported by resolve-model; the Swift app
  // will provide the on-device model natively instead.
  external: ["@meridius-labs/apple-on-device-ai"],
  // Some bundled CJS deps call require(); give ESM output a real one.
  banner: { js: "import { createRequire as __cr } from 'node:module'; const require = __cr(import.meta.url);" },
  define: { "process.env.OPENDEX_HOST_VERSION": JSON.stringify(version) },
  logLevel: "info",
  });
}

main().catch((err) => {
  console.error(err);
  process.exit(1);
});
