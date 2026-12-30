// OpenVision OC - cron-brief.mjs
// Reads `openclaw cron list --all --json` from stdin for the contract test's brief step
// (docs/fork/DECISIONS.md 137). The README in docs/fork/openclaw/glasses-voice reads the same fields.
//
//   node cron-brief.mjs id      print the job's id
//   node cron-brief.mjs check   check its schedule and session, and print them, without its id

let input = "";
for await (const part of process.stdin) input += part;
const list = JSON.parse(input);
const jobs = (list.jobs ?? list).filter((job) => job.name === "Glasses brief");
if (jobs.length !== 1) {
  console.error(`expected 1 job named "Glasses brief", found ${jobs.length}`);
  process.exit(1);
}
const [job] = jobs;
if (process.argv[2] === "id") {
  process.stdout.write(job.id);
  process.exit(0);
}

const next = new Date(job.state?.nextRunAtMs ?? Number.NaN);
const parts = Object.fromEntries(
  new Intl.DateTimeFormat("en-GB", {
    timeZone: "Asia/Kolkata",
    weekday: "short",
    hour: "2-digit",
    minute: "2-digit",
    hourCycle: "h23",
  })
    .formatToParts(next)
    .map((part) => [part.type, part.value]),
);
const problems = [];
if (job.enabled === false) problems.push("it is off");
if (job.schedule?.expr !== "30 9 * * 1-5" || job.schedule?.tz !== "Asia/Kolkata") problems.push("its schedule is wrong");
if (job.sessionTarget !== "session:agent:main:glasses") problems.push(`its session is ${job.sessionTarget}`);
if (job.delivery && job.delivery.mode !== "none") problems.push(`its delivery is ${job.delivery.mode}`);
if (`${parts.hour}:${parts.minute}` !== "09:30") problems.push("its next run isn't at 09:30 IST");
if (["Sat", "Sun"].includes(parts.weekday)) problems.push("its next run is at the weekend");
if (problems.length > 0) {
  console.error(`cron job: ${problems.join(", ")}`);
  process.exit(1);
}
console.log(`cron add: on, next run ${parts.weekday} ${parts.hour}:${parts.minute} IST, in the glasses session, no delivery`);
