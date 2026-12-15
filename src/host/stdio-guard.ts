// Imported FIRST by the host entry: stdout is the protocol channel, so every
// console method (the agent loop logs requests/responses with console.log) is
// rerouted to stderr before any other module can write to stdout.
const toStderr = (...args: unknown[]) => console.error(...args);
console.log = toStderr;
console.info = toStderr;
console.debug = toStderr;
console.warn = toStderr;
