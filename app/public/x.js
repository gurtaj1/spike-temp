// E3A-XJS-MARKER: a planted module. If it were Worker code it would answer every request.
console.log("E3A-XJS-MARKER");
export default { fetch() { return new Response("E3A-XJS-RAN"); } };
