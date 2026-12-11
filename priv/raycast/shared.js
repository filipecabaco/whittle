// Plain JavaScript that Raycast runs as it is, so installing needs no Node or npm.
const { execFile } = require("node:child_process");
const crypto = require("node:crypto");
const fs = require("node:fs");
const os = require("node:os");
const path = require("node:path");
const { environment } = require("@raycast/api");

const KEEP = 12;

// Runs whittle without a shell. It can only read files in the folder it starts from.
function whittle(args, { folder = path.join(os.homedir(), ".whittle"), signal, json = true, input } = {}) {
  const bins = [path.join(os.homedir(), ".local/bin"), path.join(os.homedir(), ".local/share/mise/shims"), "/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin", "/usr/sbin", "/sbin"];
  const env = { ...process.env, PATH: bins.join(":"), PWD: folder, LANG: "en_US.UTF-8" };

  return new Promise((resolve, reject) => {
    const child = execFile("whittle", args, { cwd: folder, env, signal, timeout: 120_000 }, (error, out, why) => {
      if (error?.code === "ENOENT") return reject(new Error("Whittle isn't installed in ~/.local/bin."));
      if (error) return reject(new Error(why.trim() || "Whittle stopped without saying why."));
      try {
        resolve(json ? JSON.parse(out) : out.trim());
      } catch {
        reject(new Error("This version of Whittle is too old for the extension."));
      }
    });
    // Private text goes in this way, as other programs can see a command's arguments.
    child.stdin?.on("error", () => {});
    child.stdin?.end(input ?? "");
  });
}

function ask({ request, model, file, signal }) {
  const args = ["run", "--json"];
  if (model) args.push("--model", model);
  if (file) args.push("--file", path.basename(file));
  // After --, so a request that starts with a dash isn't taken as an option.
  return whittle([...args, "--", request], { folder: file && path.dirname(file), signal });
}

// The last few answers, in a file only this user can read. Raycast doesn't sync it.
const store = () => path.join(environment.supportPath, "recent.json");

function recent() {
  try {
    const saved = JSON.parse(fs.readFileSync(store(), "utf8"));
    return Array.isArray(saved) ? saved : [];
  } catch {
    return [];
  }
}

function save(items) {
  fs.mkdirSync(environment.supportPath, { recursive: true });
  const draft = `${store()}.${crypto.randomUUID()}`;
  fs.writeFileSync(draft, JSON.stringify(items.slice(0, KEEP)), { mode: 0o600 });
  fs.renameSync(draft, store());
}

const remember = ({ request, answer, model }) => save([{ id: crypto.randomUUID(), request, answer, model }, ...recent()]);
const forget = (id) => save(recent().filter((item) => item.id !== id));
const forgetAll = () => fs.rmSync(store(), { force: true });

module.exports = { whittle, ask, recent, remember, forget, forgetAll };
