import { element, logoSvg } from "./dom.ts";

// The documentation is plain HTML. It reads nothing from the chain, so it loads without an RPC.
element("logo").insertAdjacentHTML("afterbegin", logoSvg(30));
