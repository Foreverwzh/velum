// 泄漏体检（docs/protect.md）：核心做出口、IPv6、DNS、UDP、时区等检查（POST /v1/checkup），
// WebRTC 只能在网页环境里测，由这里在 WebView 中用 RTCPeerConnection 采样，作为一项（id "webrtc"）并入列表。
import { useEffect, useRef, useState } from "react";
import { CircleCheck, CircleMinus, CircleX, Loader2, ShieldCheck, TriangleAlert, type LucideIcon } from "lucide-react";
import { api, errText, type CheckItem, type CheckStatus, type Checkup, type CheckupGeo } from "../api";
import { Button, cx, Notice, Panel, Section, Tag } from "./ui";
import { language, t } from "../i18n";

const STUN = "stun:stun.cloudflare.com:3478";

/** WebRTC 采样结果：srflx（STUN 看到的公网映射地址）按 IPv4 / IPv6 分开。 */
export interface RtcProbe {
  supported: boolean;
  v4: string[];
  v6: string[];
  error?: string;
}

/** 解析 ICE 候选（RFC 8839：foundation component transport priority address port typ type …）。 */
export function parseCandidate(line: string): { address: string; type: string } | undefined {
  const f = line.replace(/^a=/, "").trim().split(/\s+/);
  const i = f.indexOf("typ");
  if (f.length < 8 || i < 0 || !f[i + 1]) return undefined;
  return { address: f[4].replace(/^\[|\]$/g, ""), type: f[i + 1] };
}

/** 收集 ICE 候选，直到收集结束或超时（STUN 不通时浏览器要等它自己超时，最多 ms 毫秒）。 */
export async function probeWebRTC(ms = 8000): Promise<RtcProbe> {
  if (typeof RTCPeerConnection === "undefined") return { supported: false, v4: [], v6: [] };
  const v4 = new Set<string>();
  const v6 = new Set<string>();
  let pc: RTCPeerConnection | undefined;
  try {
    pc = new RTCPeerConnection({ iceServers: [{ urls: STUN }] });
    const conn = pc;
    const done = new Promise<void>((resolve) => {
      const timer = setTimeout(resolve, ms);
      conn.onicecandidate = (e) => {
        // candidate 为空表示收集结束
        if (!e.candidate) {
          clearTimeout(timer);
          resolve();
          return;
        }
        const c = parseCandidate(e.candidate.candidate);
        if (c?.type === "srflx") (c.address.includes(":") ? v6 : v4).add(c.address);
      };
    });
    // 只有数据通道也会收集候选，不需要麦克风 / 摄像头权限
    pc.createDataChannel("velum-checkup");
    await pc.setLocalDescription(await pc.createOffer());
    await done;
    return { supported: true, v4: [...v4], v6: [...v6] };
  } catch (e) {
    return { supported: true, v4: [...v4], v6: [...v6], error: errText(e) };
  } finally {
    pc?.close();
  }
}

const sameIp = (a: string, b: string) => a.toLowerCase() === b.toLowerCase();

/** 判定：srflx 的 IPv4 = 出口 → pass；出现其他公网地址或 IPv6 → fail；没有候选 → warn（UDP 不通，不泄漏）。 */
export function judgeWebRTC(p: RtcProbe, exitIp?: string): CheckItem {
  const item = (status: CheckStatus, detail: string): CheckItem => ({ id: "webrtc", status, title: "WebRTC", detail, data: { srflx_v4: p.v4, srflx_v6: p.v6 } });
  if (!p.supported) return item("skip", t("当前 WebView 不支持 WebRTC，无法检测"));
  const all = [...p.v4, ...p.v6];
  if (!all.length) {
    return item("warn", p.error ? t("没有拿到公网候选地址（{0}）", p.error) : t("没有拿到公网候选地址：STUN 不通，网页的 WebRTC 不会泄漏，但语音、视频通话可能用不了"));
  }
  if (!exitIp) return item("warn", t("公网候选地址 {0}，但没有取到出口 IP，无法比对", all.join(", ")));
  const v6 = p.v6.filter((a) => !sameIp(a, exitIp));
  if (v6.length) return item("fail", t("出现 IPv6 候选地址 {0}：网页可经 WebRTC 拿到你的 IPv6 地址", v6.join(", ")));
  const others = p.v4.filter((a) => !sameIp(a, exitIp));
  if (others.length) return item("fail", t("公网候选地址 {0} 与出口 {1} 不一致：网页可经 WebRTC 拿到真实地址", others.join(", "), exitIp));
  return item("pass", t("公网候选地址 {0}，与出口一致", all.join(", ")));
}

interface Result {
  checkup?: Checkup;
  error?: string;
  checks: CheckItem[];
}

/** 核心的体检与 WebRTC 采样同时进行；WebRTC 一项排在 STUN 之后（同属 UDP）。 */
async function runAll(): Promise<Result> {
  const [c, rtc] = await Promise.all([
    api.checkup().then((checkup) => ({ checkup, error: undefined }), (e) => ({ checkup: undefined, error: errText(e) })),
    probeWebRTC(),
  ]);
  const checks = [...(c.checkup?.checks ?? [])];
  const webrtc = judgeWebRTC(rtc, c.checkup?.exit?.ip);
  const at = checks.findIndex((x) => x.id === "stun");
  checks.splice(at < 0 ? checks.length : at + 1, 0, webrtc);
  return { ...c, checks };
}

// 离开诊断页再回来时保留结果；进行中的体检也继续等它
let last: Result | undefined;
let running: Promise<Result> | undefined;

function start(): Promise<Result> {
  running ??= runAll()
    .then((r) => (last = r))
    .finally(() => (running = undefined));
  return running;
}

const ICONS: Record<CheckStatus, { icon: LucideIcon; tone: string; label: string }> = {
  pass: { icon: CircleCheck, tone: "text-accent", label: t("通过") },
  warn: { icon: TriangleAlert, tone: "text-warn", label: t("需注意") },
  fail: { icon: CircleX, tone: "text-err", label: t("泄漏") },
  skip: { icon: CircleMinus, tone: "text-fg-3", label: t("跳过") },
};

function countryName(code?: string): string | undefined {
  if (!code) return undefined;
  try {
    return new Intl.DisplayNames([language === "zh" ? "zh-CN" : "en"], { type: "region" }).of(code) ?? code;
  } catch {
    return code;
  }
}

/** IP · 国家 · 运营商 · 时区 */
function geoText(g: CheckupGeo): string {
  return [g.ip, countryName(g.country), g.org, g.timezone].filter(Boolean).join(" · ");
}

export function LeakCheckup() {
  const [res, setRes] = useState(last);
  const [busy, setBusy] = useState(!!running);
  const alive = useRef(true);
  const wait = (p: Promise<Result>) => {
    setBusy(true);
    void p.then((r) => {
      if (!alive.current) return;
      setRes(r);
      setBusy(false);
    });
  };
  useEffect(() => {
    alive.current = true;
    if (running) wait(running);
    return () => {
      alive.current = false;
    };
  }, []);

  const c = res?.checkup;
  const fails = res?.checks.filter((x) => x.status === "fail").length ?? 0;
  const warns = res?.checks.filter((x) => x.status === "warn").length ?? 0;
  return (
    <Section
      title={t("泄漏体检")}
      actions={<Button size="sm" icon={ShieldCheck} loading={busy} onClick={() => wait(start())}>{res ? t("重新体检") : t("开始体检")}</Button>}
    >
      {!res ? (
        <Panel className="px-3.5 py-3 text-[12.5px] text-fg-2">
          {busy ? (
            <span className="inline-flex items-center gap-2"><Loader2 className="size-3.5 animate-spin text-fg-3" />{t("正在体检，约需 10–20 秒…")}</span>
          ) : (
            t("核对普通应用看到的出口 IP，以及 IPv6、DNS、UDP、WebRTC、时区会不会暴露真实网络，约需 10–20 秒")
          )}
        </Panel>
      ) : (
        <>
          {res.error && <div className="mb-2"><Notice tone="err">{t("体检失败：")}{res.error}</Notice></div>}
          <Panel className={cx(busy && "opacity-60 transition-opacity")}>
            <div className="flex items-start gap-3 border-b border-line px-3.5 py-2.5">
              <div className="min-w-0 flex-1 text-[12.5px]">
                <div className="flex gap-3">
                  <span className="w-[88px] shrink-0 text-fg-3">{t("出口")}</span>
                  {c?.exit ? <span className="selectable min-w-0 font-medium break-words">{geoText(c.exit)}</span>
                    : <span className="text-warn">{t("没有取到出口")}</span>}
                </div>
                {c?.direct && (
                  <div className="mt-1 flex gap-3 text-[12px] text-fg-3">
                    <span className="w-[88px] shrink-0">{t("本地网络")}</span>
                    <span className="selectable min-w-0 break-words">{geoText(c.direct)}</span>
                  </div>
                )}
              </div>
              {fails ? <Tag tone="err">{t("{0} 项泄漏", fails)}</Tag>
                : warns ? <Tag tone="warn">{t("{0} 项需注意", warns)}</Tag>
                : <Tag tone="accent">{t("未发现泄漏")}</Tag>}
            </div>
            {res.checks.map((x) => {
              const s = ICONS[x.status] ?? ICONS.skip;
              return (
                <div key={x.id} className="flex items-start gap-3 border-b border-line px-3.5 py-2.5 last:border-b-0">
                  <span title={s.label} className={cx("mt-[1px] shrink-0", s.tone)}>
                    <s.icon className="size-4" strokeWidth={1.8} aria-label={s.label} />
                  </span>
                  <div className="min-w-0 flex-1">
                    <div className="text-[12.5px] font-medium">{x.title}</div>
                    {x.detail && <div className={cx("selectable mt-0.5 text-[12px] break-words", x.status === "fail" ? "text-err" : "text-fg-2")}>{x.detail}</div>}
                  </div>
                </div>
              );
            })}
          </Panel>
          {c && (
            <p className="mt-2 px-1 text-[12px] text-fg-3">
              {t("体检于 {0}", new Date(c.finished_at * 1000).toLocaleTimeString([], { hour12: false }))}
            </p>
          )}
        </>
      )}
    </Section>
  );
}
