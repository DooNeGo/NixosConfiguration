"""kind = "vless": the outbound is built from the vless:// runtime key."""

from urllib.parse import parse_qs, unquote, urlsplit


def parse_vless(vless):
    try:
        url = urlsplit(vless)
        port = url.port
    except ValueError:
        raise SystemExit("malformed VLESS host or port") from None
    if port == 0:
        raise SystemExit("malformed VLESS host or port")
    if url.scheme != "vless" or not url.username or url.password is not None or not url.hostname:
        raise SystemExit("expected a vless:// link with uuid@host")
    # VLESS links use URI escaping, so a literal plus is part of the value.
    params = parse_qs(url.query.replace("+", "%2B"), keep_blank_values=True)
    return unquote(url.username), url.hostname, 443 if port is None else port, params


def q(params, name, default=None):
    vals = params.get(name)
    return vals[0] if vals else default


def build_outbound(vless, tag):
    uuid, host, port, params = parse_vless(vless)

    stype = q(params, "type", "tcp").lower()
    security = q(params, "security", "")
    if stype == "raw":
        stype = "tcp"
    if stype not in ("tcp", "ws"):
        raise SystemExit(f"unsupported VLESS transport: {stype}")
    if not security:
        # fallback for links without security= (reality iff pbk present):
        security = "reality" if q(params, "pbk") else "tls"
    if security not in ("none", "tls", "reality"):
        raise SystemExit("unsupported VLESS security mode")

    outbound = {
        "type": "vless",
        "tag": tag,
        "server": host,
        "server_port": port,
        "uuid": uuid,
    }

    # TLS layer -- only when the link uses tls/reality (never for security=none).
    if security in ("tls", "reality"):
        tls = {
            "enabled": True,
            "server_name": q(params, "sni", host),
            "utls": {"enabled": True, "fingerprint": q(params, "fp", "chrome")},
        }
        if security == "reality":
            # reality REQUIRES utls (checks c/e) -- utls is always emitted above.
            tls["reality"] = {
                "enabled": True,
                "public_key": q(params, "pbk", ""),
                "short_id": q(params, "sid", ""),
            }
        outbound["tls"] = tls

    # flow is TCP-only (XTLS Vision: TCP+TLS/REALITY); ws/http/httpupgrade reject it.
    flow = q(params, "flow")
    if flow and stype == "tcp":
        outbound["flow"] = flow

    # transport -- ws (the common non-tcp case). V2Ray schema: type is const
    # "ws" (NOT "websocket"), path=upgrade path, Host goes in headers.
    if stype == "ws":
        transport = {"type": "ws"}
        path = q(params, "path")
        if path:
            transport["path"] = path
        hosth = q(params, "host")
        if hosth:
            transport["headers"] = {"Host": hosth}
        ed = q(params, "ed") or q(params, "earlyData")
        if ed and ed.isdigit():
            transport["max_early_data"] = int(ed)
        outbound["transport"] = transport
    return outbound
