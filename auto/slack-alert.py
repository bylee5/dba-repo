#!/usr/bin/env python3
# =============================================================================
# auto/slack-alert.py : Slack 알림의 종류별 끄기·반복 묶기, 버튼 메시지 (alerts.sh 와 lib.sh 의 notify 가 호출)
#
#   gate <종류> <대상> <제목>          보낼지 판단. 종료 코드 10 = 보내지 않음(끔/묶음), 0 = 보냄(덧붙일 문구를 출력)
#   send <색> <제목> <본문> <종류> <대상>  봇 토큰으로 전송 (버튼 포함)
#   flush                              기간이 끝난 묶음 중 생략된 알림이 있는 것을 "종류<TAB>대상(없으면 -)<TAB>이름<TAB>요약" 으로 출력
#   list | on <종류> | off <종류> | mute <종류> <대상> <일> | unmute <종류> <대상>
#   listen                             버튼 클릭을 받는 상시 실행 (Socket Mode, slack_sdk 필요)
#
# 설정은 $STATE_DIR/alerts.json 하나: {"off": {종류: {...}}, "mute": {"종류|대상": {...}}}
# 파일이 깨졌거나 읽지 못하면 알림은 보낸다 (놓치는 것보다 나음)
# listen 이외에는 표준 라이브러리만 사용 (Python 3.9)
# =============================================================================
import contextlib, fcntl, json, os, sys, time, urllib.request

KINDS = {
    "check": "새 버전 확인 결과", "no_update": "새 버전 없음",
    "deploy_ok": "배포 성공", "deploy_fail": "배포 실패",
    "hold": "자동 배포 보류 중", "git_pull": "git pull 실패", "error": "처리 중 오류",
    "prune": "보관 정책", "prune_fail": "보관 정책 실패", "status_page": "현황 페이지 갱신 실패",
}
STATE = os.path.join(os.environ.get("STATE_DIR") or "/var/lib/dba-repo", "alerts.json")
API = (os.environ.get("SLACK_API_URL") or "https://slack.com/api/").rstrip("/") + "/"
PROXY = os.environ.get("SLACK_PROXY") or None
SUPPRESSED = 10
KEEP_TITLES = 5


# ---------- 설정 파일 ----------
def load():
    try:
        with open(STATE, encoding="utf-8") as f:
            d = json.load(f)
    except FileNotFoundError:
        d = {}
    return {"off": dict(d.get("off") or {}), "mute": dict(d.get("mute") or {})}


@contextlib.contextmanager
def edit():
    """잠그고 읽어서 고친 뒤 통째로 바꿔 쓴다 (매일 실행과 버튼 처리가 동시에 고칠 수 있음)"""
    os.makedirs(os.path.dirname(STATE), exist_ok=True)
    with open(STATE + ".lock", "w") as lk:
        fcntl.flock(lk, fcntl.LOCK_EX)
        try:
            d = load()
        except (ValueError, AttributeError, TypeError) as e:
            print(f"alerts.json 을 읽지 못해 초기화함 (원본: alerts.json.bad): {e}", file=sys.stderr)
            os.replace(STATE, STATE + ".bad")
            d = load()
        yield d
        tmp = STATE + ".tmp"
        with open(tmp, "w", encoding="utf-8") as f:
            json.dump(d, f, ensure_ascii=False, indent=1)
        os.replace(tmp, STATE)


def key(kind, target):
    return f"{kind}|{target}"


def label(kind, target=""):
    return KINDS.get(kind, kind) + (f" ({target})" if target else "")


def when(ts):
    return time.strftime("%m-%d %H:%M", time.localtime(ts))


def summary(m):
    lines = [f"묶는 동안 {m['count']}번 생략"]
    lines += [f"• {t}" for t in m.get("titles", [])]
    if m["count"] > len(m.get("titles", [])):
        lines.append(f"• … (최근 {KEEP_TITLES}개만 표시)")
    return "\n".join(lines)


def gate(kind, target, title):
    if kind not in KINDS:
        return 0
    with edit() as d:
        if kind in d["off"]:
            d["off"][kind]["count"] = d["off"][kind].get("count", 0) + 1
            return SUPPRESSED
        m = d["mute"].get(key(kind, target))
        if not m:
            return 0
        if time.time() < m["until"]:
            m["count"] = m.get("count", 0) + 1
            m["titles"] = (m.get("titles", []) + [f"{when(time.time())} {title}"])[-KEEP_TITLES:]
            return SUPPRESSED
        del d["mute"][key(kind, target)]
    if m.get("count"):
        print(summary(m))
    return 0


def flush():
    with edit() as d:
        done = {k: m for k, m in d["mute"].items() if time.time() >= m["until"]}
        for k in done:
            del d["mute"][k]
    for k, m in done.items():
        kind, target = k.split("|", 1)
        if m.get("count") and kind not in d["off"]:
            print(kind, target or "-", label(kind, target), summary(m).replace("\n", "\\n"), sep="\t")


def set_off(kind, by):
    with edit() as d:
        d["off"][kind] = {"by": by, "at": int(time.time()), "count": 0}


def set_on(kind):
    with edit() as d:
        d["off"].pop(kind, None)


def set_mute(kind, target, days, by):
    until = int(time.time() + days * 86400)
    with edit() as d:
        old = d["mute"].get(key(kind, target), {})
        d["mute"][key(kind, target)] = {"until": until, "by": by, "count": old.get("count", 0),
                                        "titles": old.get("titles", [])}
    return until


def unmute(kind, target):
    with edit() as d:
        d["mute"].pop(key(kind, target), None)


# ---------- 메시지 ----------
def esc(s):
    return s.replace("&", "&amp;").replace("<", "&lt;").replace(">", "&gt;")


def section(text):
    if len(text) > 2900:      # Slack 제한 3000자
        text = text[:2890] + "…" + ("\n```" if text[:2890].count("```") % 2 else "")
    return {"type": "section", "text": {"type": "mrkdwn", "text": text}}


def button(text, action, style=None, confirm=None, **value):
    b = {"type": "button", "action_id": action, "text": {"type": "plain_text", "text": text},
         "value": json.dumps(value, ensure_ascii=False)}
    if style:
        b["style"] = style
    if confirm:
        b["confirm"] = {"title": {"type": "plain_text", "text": "알림 끄기"},
                        "text": {"type": "plain_text", "text": confirm},
                        "confirm": {"type": "plain_text", "text": "끄기"},
                        "deny": {"type": "plain_text", "text": "취소"}}
    return b


def controls(kind, target, status=None):
    """메시지 아래 설정 줄. status=(문구, 되돌리는 action) 이면 적용된 상태를 보여 준다"""
    v = {"k": kind, "t": target}
    if status:
        text, undo = status
        return [{"type": "context", "block_id": "alert_status", "elements": [{"type": "mrkdwn", "text": text}]},
                {"type": "actions", "block_id": "alert_actions", "elements": [
                    button("켜기" if undo == "on" else "해제", undo, **v), button("알림 설정", "settings", **v)]}]
    return [{"type": "actions", "block_id": "alert_actions", "elements": [
        button("1일 묶기", "mute1", **v), button("7일 묶기", "mute7", **v),
        button("이 종류 끄기", "off", style="danger",
               confirm=f"'{KINDS[kind]}' 알림을 모든 저장소에서 끕니다. '알림 설정'에서 다시 켤 수 있습니다.", **v),
        button("알림 설정", "settings", **v)]}]


def settings_blocks():
    d = load()
    out = [section("*알림 설정* (dba-repo)")]
    for kind, name in KINDS.items():
        o = d["off"].get(kind)
        s = section(f"{name}: " + (f"*끔* (설정: {o['by']}, {when(o['at'])}, {o.get('count', 0)}번 생략)" if o else "켜짐"))
        s["accessory"] = button("켜기", "on", k=kind, t="") if o else button("끄기", "off", k=kind, t="")
        out.append(s)
    mutes = [(k, m) for k, m in sorted(d["mute"].items()) if m["until"] > time.time()]
    if mutes:
        out += [{"type": "divider"}, section("*묶는 중*")]
    for k, m in mutes[:30]:   # 메시지당 블록 50개 제한
        kind, target = k.split("|", 1)
        s = section(f"{label(kind, target)}: ~{when(m['until'])} (설정: {m['by']}, {m.get('count', 0)}번 생략)")
        s["accessory"] = button("해제", "unmute", k=kind, t=target)
        out.append(s)
    return out


# ---------- Slack 호출 ----------
def token(var):
    path = os.environ.get(var) or ""
    try:
        with open(path) as f:
            return f.read().strip()
    except OSError:
        return ""


def post(url, body, auth=None):
    h = {"Content-Type": "application/json; charset=utf-8"}
    if auth:
        h["Authorization"] = "Bearer " + auth
    op = urllib.request.build_opener(urllib.request.ProxyHandler({"http": PROXY, "https": PROXY} if PROXY else {}))
    with op.open(urllib.request.Request(url, json.dumps(body).encode(), h), timeout=30) as r:
        return r.read().decode()


def api(method, body):
    r = json.loads(post(API + method, body, token("SLACK_BOT_TOKEN_FILE")))
    if not r.get("ok"):
        raise RuntimeError(f"{method}: {r.get('error')}")
    return r


def send(color, title, text, kind, target):
    blocks = [section(f"*{esc(title)}*")]
    if text:
        blocks.append(section(esc(text)))
    if kind in KINDS:
        blocks += controls(kind, target)
    api("chat.postMessage", {"channel": os.environ["SLACK_CHANNEL"],
                             "attachments": [{"color": color, "fallback": title, "blocks": blocks}]})


# ---------- 버튼 처리 ----------
def handle(p):
    act = p["actions"][0]
    action, v = act["action_id"], json.loads(act["value"])
    kind, target, uid = v["k"], v["t"], p["user"]["id"]
    by = f"<@{uid}>"
    reply = p.get("response_url")
    in_settings = bool(p.get("container", {}).get("is_ephemeral"))
    allowed = (os.environ.get("SLACK_ALLOWED_USERS") or "").split()
    if allowed and uid not in allowed and action != "settings":
        post(reply, {"response_type": "ephemeral", "replace_original": False, "text": "알림 설정을 바꿀 권한이 없습니다."})
        return
    if kind not in KINDS:
        return
    status = None
    if action in ("mute1", "mute7"):
        days = int(action[4:])
        until = set_mute(kind, target, days, by)
        status = (f"{label(kind, target)}: {days}일간 묶음 (설정: {by}, ~{when(until)})", "unmute")
    elif action == "off":
        set_off(kind, by)
        status = (f"{label(kind)} 알림 끔 (설정: {by})", "on")
    elif action == "on":
        set_on(kind)
    elif action == "unmute":
        unmute(kind, target)
    elif action != "settings":
        return
    print(f"{action} {kind} {target} ({uid})", flush=True)

    if action == "settings" or in_settings:
        # 누른 사람에게만 보이는 설정 화면. 그 안에서 누르면 같은 화면을 새로 그린다
        post(reply, {"response_type": "ephemeral", "replace_original": in_settings,
                     "text": "알림 설정", "blocks": settings_blocks()})
        return
    # 원래 메시지: 제목·본문은 그대로 두고 설정 줄만 바꾼다
    a = p["message"]["attachments"][0]
    blocks = [b for b in a["blocks"] if b.get("block_id") not in ("alert_status", "alert_actions")]
    api("chat.update", {"channel": p["container"]["channel_id"], "ts": p["container"]["message_ts"],
                        "attachments": [{"color": "#" + a.get("color", "808080").lstrip("#"),
                                         "fallback": a.get("fallback", ""),
                                         "blocks": blocks + controls(kind, target, status)}]})


def listen():
    import logging, threading
    from slack_sdk import WebClient
    from slack_sdk.socket_mode import SocketModeClient
    from slack_sdk.socket_mode.response import SocketModeResponse
    logging.basicConfig(level=logging.INFO, format="%(levelname)s %(message)s")
    app = token("SLACK_APP_TOKEN_FILE")
    if not app or not token("SLACK_BOT_TOKEN_FILE"):
        sys.exit("[오류] 앱 토큰(xapp-) 또는 봇 토큰(xoxb-) 파일이 없습니다")

    def on_request(client, req):
        client.send_socket_mode_response(SocketModeResponse(envelope_id=req.envelope_id))   # 3초 안에 응답
        if req.type != "interactive" or req.payload.get("type") != "block_actions":
            return
        try:
            handle(req.payload)
        except Exception:
            logging.exception("버튼 처리 실패")

    c = SocketModeClient(app_token=app, web_client=WebClient(base_url=API, proxy=PROXY), proxy=PROXY)
    c.socket_mode_request_listeners.append(on_request)
    c.connect()
    print("Slack 연결됨 (Socket Mode)", flush=True)
    threading.Event().wait()


def show():
    d = load()
    for kind, name in KINDS.items():
        o = d["off"].get(kind)
        print(f"{kind:12} {'끔  ' if o else '켜짐'} {name}" + (f"  (설정: {o['by']}, {o.get('count', 0)}번 생략)" if o else ""))
    for k, m in sorted(d["mute"].items()):
        if m["until"] > time.time():
            print(f"묶는 중: {k.replace('|', ' ')}  ~{when(m['until'])}  (설정: {m['by']}, {m.get('count', 0)}번 생략)")


def main(a):
    cmd, a = (a[0] if a else "list"), a[1:]
    if cmd in ("on", "off", "mute", "unmute") and (not a or a[0] not in KINDS):
        sys.exit("[오류] 종류: " + " ".join(KINDS))
    if cmd == "gate": return gate(*a)
    if cmd == "send":
        try:
            return send(*a)
        except (OSError, ValueError, RuntimeError) as e:
            sys.exit(f"    Slack 봇: {e}")
    if cmd == "flush": return flush()
    if cmd == "listen": return listen()
    if cmd == "on": set_on(a[0])
    elif cmd == "off": set_off(a[0], "서버")
    elif cmd == "mute" and len(a) == 3 and a[2].isdigit() and int(a[2]) > 0: set_mute(a[0], a[1], int(a[2]), "서버")
    elif cmd == "unmute" and len(a) == 2: unmute(a[0], a[1])
    elif cmd != "list": sys.exit("[오류] 사용법: list | on <종류> | off <종류> | mute <종류> <대상> <일> | unmute <종류> <대상>")
    show()


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
