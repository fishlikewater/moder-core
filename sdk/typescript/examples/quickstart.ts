import { ModerClient } from "../src/client.js";

const client = new ModerClient({
  command: process.env.MODER_CORE ?? "moder-core",
  args: ["serve", "--stdio"],
});

try {
  client.start();
  const initialized = await client.initialize({
    protocolVersion: "mbp/1",
    clientInfo: { name: "moder-example-host", version: "0.1.10" },
    capabilities: { capabilityDiscovery: true },
  });
  console.log(initialized.serverInfo);
} finally {
  client.close();
}
