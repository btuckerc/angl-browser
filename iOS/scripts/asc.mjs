// App Store Connect support for the angl build machine. No Apple ID credentials
// are needed. Use the team's existing App Store Connect API signing key.
import { createPrivateKey, sign } from "node:crypto";
import { mkdirSync, readFileSync, writeFileSync } from "node:fs";
import { homedir } from "node:os";
import { pathToFileURL } from "node:url";

const { ASC_KEY_ID: kid, ASC_ISSUER_ID: iss } = process.env;
if (!kid || !iss) throw Error("Set ASC_KEY_ID and ASC_ISSUER_ID");
const key = createPrivateKey(readFileSync(`${homedir()}/.appstoreconnect/private_keys/AuthKey_${kid}.p8`));
const bundleId = "dev.btuckerc.angl";
const profileName = "angl iOS App Store";

function bearer() {
  const iat = Math.floor(Date.now() / 1000);
  const encode = value => Buffer.from(JSON.stringify(value)).toString("base64url");
  const input = [encode({ alg: "ES256", kid, typ: "JWT" }),
    encode({ iss, iat, exp: iat + 600, aud: "appstoreconnect-v1" })].join(".");
  const signature = sign("sha256", Buffer.from(input), { key, dsaEncoding: "ieee-p1363" });
  return input + "." + signature.toString("base64url");
}

export async function api(method, path, data) {
  const response = await fetch("https://api.appstoreconnect.apple.com/v1/" + path, {
    method, redirect: "error", signal: AbortSignal.timeout(60000),
    headers: { authorization: "Bearer " + bearer(), "content-type": "application/json" },
    body: data && JSON.stringify({ data }),
  });
  if (response.status === 204) return;
  const json = await response.json();
  if (!response.ok) {
    const problems = json.errors?.map(e => e.detail ?? e.title).join(", ");
    throw Error(`${method} ${path} returned ${response.status} ${problems ?? ""}`);
  }
  return json.data;
}

export async function appRecord() {
  const apps = await api("GET", "apps?filter[bundleId]=" + bundleId);
  const app = apps.find(a => a.attributes.bundleId === bundleId);
  if (!app) throw Error("Create an App Store Connect record for " + bundleId);
  return app;
}

async function profile() {
  const bundles = await api("GET", "bundleIds?filter[identifier]=" + bundleId);
  const bundle = bundles.find(b => b.attributes.identifier === bundleId && b.attributes.seedId === "7F3KV9WTNW");
  if (!bundle) throw Error("No matching bundle ID for this team");
  const profiles = await api("GET", "bundleIds/" + bundle.id + "/profiles?limit=200");
  let record = profiles.find(p => p.attributes.name === profileName);
  if (!record) {
    const certs = (await api("GET", "certificates?filter[certificateType]=DISTRIBUTION"))
      .filter(c => new Date(c.attributes.expirationDate) > new Date());
    if (!certs.length) throw Error("No current Apple Distribution certificate");
    record = await api("POST", "profiles", {
      type: "profiles", attributes: { name: profileName, profileType: "IOS_APP_STORE" },
      relationships: {
        bundleId: { data: { type: "bundleIds", id: bundle.id } },
        certificates: { data: certs.map(({ id }) => ({ type: "certificates", id })) },
      },
    });
  }
  const { attributes: p } = await api("GET", "profiles/" + record.id);
  if (p.profileType !== "IOS_APP_STORE" || p.profileState !== "ACTIVE" || !p.profileContent)
    throw Error("The existing profile needs renewal in Apple Developer");
  const directory = homedir() + "/Library/Developer/Xcode/UserData/Provisioning Profiles";
  mkdirSync(directory, { recursive: true });
  writeFileSync(directory + "/" + p.uuid + ".mobileprovision", Buffer.from(p.profileContent, "base64"), { mode: 0o600 });
  console.log(profileName + " profile installed, valid until " + p.expirationDate);
}

async function status(version) {
  const app = await appRecord();
  console.log(app.attributes.name, app.id);
  const filter = version ? "&filter[version]=" + encodeURIComponent(version) : "";
  const builds = await api("GET", `builds?filter[app]=${app.id}&sort=-uploadedDate&limit=3${filter}`);
  const groups = await api("GET", `apps/${app.id}/betaGroups?limit=200`);
  for (const build of builds) {
    const { attributes: a } = build;
    console.log(a.version, a.processingState, a.uploadedDate, a.expired ? "expired" : "");
    if (a.processingState !== "VALID") continue;
    const { attributes: state } = await api("GET", `builds/${build.id}/buildBetaDetail`);
    console.log("Internal", state.internalBuildState, "External", state.externalBuildState);
    for (const { id, attributes: g } of groups) {
      const linked = await api("GET", `betaGroups/${id}/relationships/builds?limit=200`);
      if (linked.some(item => item.id === build.id)) {
        console.log(g.name, g.publicLinkEnabled ? g.publicLink : "");
      }
    }
  }
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
  switch (process.argv[2]) {
    case "profile": await profile(); break;
    case "status": await status(process.argv[3]); break;
    default: throw Error("Use profile or status [build-number]");
  }
}
