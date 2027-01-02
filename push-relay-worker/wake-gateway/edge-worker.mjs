import { connect } from "cloudflare:sockets";
import { createWakeEdge } from "./edge.mjs";

export default createWakeEdge(connect);
