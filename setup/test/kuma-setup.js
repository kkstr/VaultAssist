// Run inside the Uptime Kuma container by dashboard.sh here: a login, two monitors and an API key, as k would click them.
const { io } = require("/app/node_modules/socket.io-client");
const [user, password] = process.argv.slice(2);
const socket = io("http://127.0.0.1:3001", { reconnectionDelayMax: 1000 });
const call = (name, ...values) => new Promise((resolve, reject) => {
  setTimeout(() => reject(new Error(name + " took too long")), 20000).unref();
  socket.emit(name, ...values, (answer) => (answer.ok ? resolve(answer) : reject(new Error(name + ": " + answer.msg))));
});
const monitor = (name, hostname, port) => ({
  type: "port", name, hostname, port, interval: 20, retryInterval: 20, resendInterval: 0, maxretries: 0, timeout: 5,
  accepted_statuscodes: ["200-299"], notificationIDList: {}, conditions: [], active: true,
});
let started = false;
socket.on("connect", async () => {
  if (started) return;
  started = true;
  // It takes calls a little later than connections, and forgets the ones in between.
  const setUp = () => call("setup", user, password);
  try {
    await new Promise((next) => setTimeout(next, 5000));
    await setUp().catch(setUp);
    await call("login", { username: user, password, token: "" });
    await call("add", monitor("Up", "127.0.0.1", 3001));
    if (process.argv[4] === "down") await call("add", monitor("Private name", "127.0.0.1", 9));
    const made = await call("addAPIKey", { name: "dashboard", expires: null, active: true });
    console.log(made.key);
    process.exit(0);
  } catch (e) { console.error(e.message); process.exit(1); }
});
setTimeout(() => { console.error("Uptime Kuma did not start"); process.exit(1); }, 120000);
