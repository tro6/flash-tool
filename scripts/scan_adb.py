#!/usr/bin/env python3
"""
Fast parallel local-network ADB (:5555) scanner.
Prints live progress lines to stderr ("PROGRESS <done> <total>") and
discovered <ip>:5555 endpoints to stdout.
"""

import concurrent.futures
import ipaddress
import re
import socket
import subprocess
import sys


def get_local_ips():
    ips = set()
    try:
        out = subprocess.check_output(["ipconfig"], text=True, errors="replace")
        for m in re.finditer(r"IPv4 Address[^\d]*(\d+\.\d+\.\d+\.\d+)", out):
            ips.add(m.group(1))
    except Exception:
        pass
    try:
        hostname = socket.gethostname()
        for info in socket.getaddrinfo(hostname, None, socket.AF_INET):
            ips.add(info[4][0])
    except Exception:
        pass
    return {ip for ip in ips if not ip.startswith("127.") and not ip.startswith("169.254.")}


def get_arp_ips():
    ips = set()
    try:
        out = subprocess.check_output(["arp", "-a"], text=True, errors="replace")
        for m in re.finditer(r"\b(\d+\.\d+\.\d+\.\d+)\b", out):
            ip = m.group(1)
            if not ip.startswith("224.") and not ip.startswith("239.") and not ip.startswith("255."):
                ips.add(ip)
    except Exception:
        pass
    return ips


def check_port(ip, port=5555, timeout=0.35):
    s = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
    s.settimeout(timeout)
    try:
        if s.connect_ex((ip, port)) == 0:
            return ip
    except OSError:
        pass
    finally:
        s.close()
    return None


def main():
    local_ips = get_local_ips()
    candidates = set()

    # Always include Direct Ethernet STB IP first
    candidates.add("192.168.10.100")

    for ip in local_ips:
        try:
            net = ipaddress.IPv4Network(f"{ip}/24", strict=False)
            for host in net.hosts():
                h = str(host)
                if h not in local_ips:
                    candidates.add(h)
        except Exception:
            pass

    for ip in get_arp_ips():
        if ip not in local_ips and not ip.endswith(".255") and not ip.endswith(".0"):
            candidates.add(ip)

    ordered = sorted(candidates, key=lambda x: tuple(int(p) for p in x.split(".")))
    total = len(ordered)
    if total == 0:
        return

    found = []
    done = 0
    with concurrent.futures.ThreadPoolExecutor(max_workers=64) as ex:
        futs = {ex.submit(check_port, ip): ip for ip in ordered}
        for fut in concurrent.futures.as_completed(futs):
            done += 1
            if done % 10 == 0 or done == total:
                print(f"PROGRESS {done} {total}", file=sys.stderr, flush=True)
            res = fut.result()
            if res:
                found.append(res)

    for ip in sorted(found, key=lambda x: tuple(int(p) for p in x.split("."))):
        print(f"{ip}:5555", flush=True)


if __name__ == "__main__":
    main()
