"""Assemble a read-only evidence snapshot. Incomplete or stale evidence cannot pass."""
import csv
import datetime as dt
import hashlib
import itertools
import json
import os
from pathlib import Path
import statistics
import sys

ROOT = Path("build/reports")
STAGES = ["offline", "asan-ubsan", "thread", "drift", "soak"]
LABEL = ["Release 离线套件", "ASan + UBSan", "TSan", "漂移矩阵", "双进程墙钟测试"]

def digest(path):
    return hashlib.sha256(Path(path).read_bytes()).hexdigest()

def require(value, message):
    if not value:
        raise ValueError(message)

def validate_matrix(rows):
    sizes = (64, 128, 256, 512, 1024)
    rates = (0, 50, -50, 100, -100, 200, -200)
    daily = [(1024, 64), (64, 1024), (1024, 128), (128, 1024),
             (512, 512), (128, 128), (64, 64), (1024, 1024)]
    cases = {(*x, 3600) for x in itertools.product(sizes, sizes, rates)}
    cases.update((a, b, ppm, 86400) for a, b in daily for ppm in (-200, 200))
    require(len(rows) == len(cases), "漂移矩阵缺行或重复")
    for r in rows:
        key = (r["in"], r["out"], r["ppm"], r["seconds"])
        require(key in cases, f"重复或未知组合 {key}")
        cases.remove(key)
        require(r["rendered"] == r["seconds"] * 48000, "模拟时长不足")
        require(not any(r[k] for k in ("underflow", "overflow", "skipped", "invalid", "failure")),
                f"稳态计数异常 {key}")
        require(0 <= r["q_min"] <= r["q_p50"] <= r["q_max"] <= 8192, "水位越界")
        require(abs(r["first"] - r["last"]) <= r["out"], "首尾水位变化超出目标块")
        require(r["effective_peak_delta"] <= r["out"], "消除块内相位后的水位偏移过大")
        require(abs(r["ppm_mean"] - r["ppm"]) <= 1, "平均修正量偏差过大")
        require(r["jitter_ms"] == (0.5 if 64 in key[:2] else 1.0), "抖动条件缺失")

def validate_soak(rows):
    require(len({r["start_ticks"] for r in rows}) == 1, "起点不一致")
    require(len({r["pid"] for r in rows}) == 2, "进程数异常")
    require(len({r["goal"] for r in rows}) == 1, "帧目标不一致")
    for role in ("producer", "consumer"):
        series = [r for r in rows if r["role"] == role]
        require(series and len({r["pid"] for r in series}) == 1, "进程已更换")
        end = series[-1]
        require(end["event"] == "complete" and all(x["event"] == "sample" for x in series[:-1]),
                "未正常结束")
        require(end["awake_s"] >= 28800 and end["frames"] == end["goal"] >= 28800*48000,
                "有效测试不足 8 小时")
        require(len(series) >= 481 and series[0]["frames"] == 512, "缺少分钟采样")
        require(all(a["awake_s"] < b["awake_s"] and 0 <= b["frames"] - a["frames"] <= 60*48000
                    for a, b in zip(series, series[1:])), "单调时间回退或帧记录中断")
        require(all(r["ratio_sweep"] and r["max_error"] <= 0.0001 and not any(
            r[k] for k in ("underflows", "overflows", "skipped", "nonfinite", "mismatches", "silence_blocks"))
                    for r in series), "静音、丢帧、非有限值或样本误差超限")
        if role == "consumer":
            require(end["input_cursor"] == end["frames"], "未排空输入")

def validate_suite(stage, text):
    programs = ["DriverHost", "IPC", "Retire", "Recovery", "OfflineHarness", "DriftMatrix", "RoutePolicy"]
    if stage != "thread":
        programs.append("EndToEnd")
        require("PASS IPC sessions=24" in text, "跨进程记录缺失")
    if stage == "offline":
        require("PASS realtime graph" in text, "实时符号审计缺失")
    require("PASS boundaries" in text and text.count("zeroRepairs=0 protected=0") == 12,
            "隔离或历史序列记录缺失")
    for name in programs:
        require("PASS " + name + " duration_s=" in text, "缺少 " + name)
    require("PASS threads frames=8000003" in text and "PASS recovery scenarios=14" in text,
            "线程或故障组缺失")

def collect(stage, seed):
    for path in sorted(ROOT.glob("*-" + stage + "/run.json"), reverse=True):
        item = json.loads(path.read_text())
        if item["seed"] != seed or item["stage"] != stage:
            continue
        directory = path.parent
        info = {"run": directory.name, "status": item["status"], "start": item["start"],
                "duration_s": item.get("duration_s"), "seed": seed, "metadata": item["metadata"]}
        if item["status"] == "RUNNING":
            try:
                os.kill(item["pid"], 0)
            except (KeyError, ProcessLookupError):
                info.update(status="BLOCKED", reason="执行进程已退出，缺少结束记录")
            return info, []
        if item["status"] != "PASS":
            info["reason"] = f"exit={item.get('exit')} seed={seed}"
            return info, []
        try:
            require(item["exit"] == 0 and item["sources"], "执行信息不完整")
            for source, expected in item["sources"].items():
                if not Path(source).is_file() or digest(source) != expected:
                    info.update(status="BLOCKED", reason=f"文件已变化，须重跑 {source}")
                    return info, []
            require(digest(item["argv"][0]) == item["binary_sha256"], "执行文件变化")
            logs = {k: digest(directory / k) for k in ("stdout.log", "stderr.log")}
            require(logs == item.get("logs", logs), "日志已变动")
            info["logs"] = logs
            text = (directory / "stdout.log").read_text()
            require(not (directory / "stderr.log").read_text().strip(), "标准错误流需复核")
            if stage in ("drift", "soak"):
                rows = [json.loads(line) for line in text.splitlines()]
                require(all(r["seed"] == seed for r in rows), "seed 不匹配")
                if stage == "drift":
                    validate_matrix(rows)
                else:
                    validate_soak(rows)
                return info, rows
            validate_suite(stage, text)
        except (OSError, KeyError, ValueError, IndexError) as error:
            info.update(status="FAIL", reason=str(error))
        return info, []
    return {"status": "NOT RUN", "reason": "缺少同 seed 记录"}, []

def export_csv(path, rows):
    with path.open("w", newline="") as target:
        writer = csv.DictWriter(target, fieldnames=rows[0].keys())
        writer.writeheader()
        writer.writerows(rows)

def main():
    if len(sys.argv) != 3 or sys.argv[1] != "offline":
        raise SystemExit("Only STAGE=offline is supported")
    seed = int(sys.argv[2])
    os.umask(0o077)
    now = dt.datetime.now(dt.timezone.utc)
    dest = ROOT / (now.strftime("%Y%m%dT%H%M%S.%fZ") + "-summary")
    dest.mkdir(parents=True)
    info = {}
    data = {}
    for stage in STAGES:
        info[stage], data[stage] = collect(stage, seed)
    success = all(info[s]["status"] == "PASS" for s in STAGES)
    lines = ["# DellAudio 阶段 A 离线验收记录", "",
             f"生成于 {now.isoformat(timespec='seconds')}，seed 为 {seed}。",
             "", "**" + ("PASS · 仅限离线逻辑和仿真" if success else "尚未通过 · 见分项状态") + "**", "",
             "| 检查 | 结果 | 运行秒数 | 证据或原因 |", "|---|---|---:|---|"]
    for label, stage in zip(LABEL, STAGES):
        x = info[stage]
        link = ""
        if "run" in x:
            base = "../" + x["run"] + "/"
            link = f"[参数]({base}run.json) · [标准输出]({base}stdout.log) · [错误]({base}stderr.log)"
        lines.append(f"| {label} | {x['status']} | {x.get('duration_s') or '—'} | {link} {x.get('reason', '')} |")
    if info["offline"]["status"] == "PASS":
        text = (ROOT / info["offline"]["run"] / "stdout.log").read_text()
        prefixes = ("PASS DriverHost checks", "PASS IPC sessions", "PASS concurrent", "PASS recovery",
                    "exact ", "faults ", "tone ", "sweep ", "continuous ", "PASS ordering",
                    "PASS route ", "PASS store ", "PASS driver ->")
        lines.extend(["", "## 测量摘要", "", "```text",
                      *[line for line in text.splitlines() if line.startswith(prefixes)], "```"])
    matrix = data["drift"]
    if matrix:
        export_csv(dest / "drift.csv", matrix)
        delta = max(abs(r["first"] - r["last"]) for r in matrix)
        lines.extend(["", "## 虚拟时间", "",
            f"[矩阵明细](drift.csv) 共 {len(matrix)} 行，合计 {sum(r['seconds'] for r in matrix)//3600} 小时。"
            f"排队范围 {min(r['q_min'] for r in matrix)} 到 {max(r['q_max'] for r in matrix)} 帧，"
            f"首末 5 分钟中位数差最大 {delta} 帧，均未超过各自输出块长。"
            f"消除块内相位后的最大偏移为 {max(r['effective_peak_delta'] for r in matrix):.4f} 帧。"
            "欠载、溢出及跳帧均为 0。", "",
            "CPU 用测试进程 CPU 秒除以模拟音频秒，包含合成源和统计开销，不代表实际设备负载。", "",
            "| 输入 → 输出 | ppm | 小时 | 首 → 末中位帧 | P05 / P50 / P95 帧 | 修正均值 ppm | CPU 单核等效 |",
            "|---|---:|---:|---:|---|---:|---:|"])
        for r in matrix:
            if r["seconds"] == 86400 or r["in"] == r["out"] == 512:
                lines.append(f"| {r['in']} → {r['out']} | {r['ppm']} | {r['seconds']//3600} | "
                             f"{r['first']} → {r['last']} | {r['q_p05']} / {r['q_p50']} / {r['q_p95']} | "
                             f"{r['ppm_mean']:.4f} | {r['cpu_percent']:.4f}% |")
    soak = data["soak"]
    if soak:
        export_csv(dest / "soak.csv", soak)
        lines.extend(["", "## 双进程墙钟", "",
            "[每分钟采样](soak.csv) 使用单调时钟。调度迟到以计划唤醒时间为起点，超过一周期的样本全部保留。"
            "延迟使用 1 µs 宽的桶和精确最大值。超过 10 ms 的分位数以上界最大值表示。", "",
            "| 进程 | 有效秒 | 睡眠空洞秒 | 帧数 | 迟到 P50 / P99 / P99.9 / max 毫秒 | 超周期次数 | 反压次数 |",
            "|---|---:|---:|---:|---|---:|---:|"])
        for row in (r for r in soak if r["event"] == "complete"):
            late = " / ".join(f"{row['late_ns_'+k]/1e6:.3f}" for k in ["p50", "p99", "p999", "max"])
            lines.append(f"| {row['role']} | {row['awake_s']:.3f} | {row['sleep_gap_s']:.6f} | "
                         f"{row['frames']:,} | {late} | {row['late_over_period']} | {row['backpressure']} |")
        lines.extend(["", "| 进程 | CPU 单核 | 峰值 footprint / RSS MiB | 首末 30 分钟 footprint 中位差 MiB | 中断 / 空闲唤醒 | 工作 P99.9 / max 毫秒 |",
                      "|---|---:|---|---:|---|---|"])
        for role in ("producer", "consumer"):
            series = [r for r in soak if r["role"] == role]
            r = series[-1]
            mib = 1024**2
            memory = [a["footprint"]/mib for a in series[2:-1]]
            d = statistics.median(memory[-30:]) - statistics.median(memory[:30])
            lines.append(f"| {role} | {r['cpu_ns']/1e7/r['awake_s']:.4f}% | "
                         f"{r['peak_footprint']/mib:.2f} / {r['peak_rss']/mib:.2f} | {d:+.3f} | "
                         f"{r['interrupt_wakes']:,} / {r['idle_wakes']:,} | "
                         f"{r['work_ns_p999']/1e6:.3f} / {r['work_ns_max']/1e6:.3f} |")
        lines.extend(["", f"最大样本绝对误差 {max(a['max_error'] for a in soak):.8f}，"
                      "超限样本、非有限值、欠载、溢出、补静音和跳帧均为 0。"])
    lines.extend(["", "## 验收边界", "",
        "TSan 下跳过跨进程传输，另由 Release 与 ASan + UBSan 执行。Swift 使用 ASan 和 TSan，UBSan 用于 C。",
        "", "真实 HAL 加载、跨域身份、路由、硬件性能、听感、安装及回滚均为 NOT RUN。"
        "本次没有安装系统组件，无需回滚。"])
    (dest / "report.md").write_text("\n".join(lines)+"\n")
    (dest / "evidence.json").write_text(json.dumps(info, ensure_ascii=False, indent=2)+"\n")
    print(dest / "report.md")
    for stage in STAGES:
        print(stage, info[stage]["status"], info[stage].get("reason", ""))
    return 0 if success else 1

if __name__ == "__main__":
    sys.exit(main())
