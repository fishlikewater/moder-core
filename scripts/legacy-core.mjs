export const LEGACY_CORE_RELEASE = Object.freeze({
  version: "0.1.10",
  tag: "v0.1.10",
  contract: Object.freeze({
    schema: "schema/mbp-v1.schema.json",
    schemaSha256: "b40db4b506b18bb988fab6056fa2dd87c14ecf9d5015fd19539c1f4dbc199921",
    fixtures: "fixtures/mbp",
    fixturesSha256: "3b3e193bf136ec73c2c72a1aa3c826cdff7e0e448688bdd67ee459ca22701988",
    fixtureCount: 12,
  }),
  archives: Object.freeze({
    "win32-x64": Object.freeze({
      file: "moder-core-0.1.10-win32-x64.tar.gz",
      sha256: "8217fa9b8e4caa6b5027490c7b64501e75d31acce51721eab4c23fbd71103598",
    }),
    "linux-x64": Object.freeze({
      file: "moder-core-0.1.10-linux-x64.tar.gz",
      sha256: "33167e818be5354c66202606f4d04ae08d2d16fd79fbbe832b0c4612f8f398c6",
    }),
    "darwin-arm64": Object.freeze({
      file: "moder-core-0.1.10-darwin-arm64.tar.gz",
      sha256: "c9af29866add3af896aa31edacb9f5bd4a991094da59ba512989365b55d26daf",
    }),
  }),
});
