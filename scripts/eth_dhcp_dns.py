#!/usr/bin/env python3
"""
Minimal DHCPv4 + DNS server for Direct Ethernet TR-069 ADB unlock on Jio STB.

- DHCP (UDP 67): Leases --stb-ip (default 192.168.10.100) with gateway and DNS
  pointing to --host-ip (default 192.168.10.1).
- DNS  (UDP 53): Resolves acs.oss.jio.com -> --host-ip; returns NXDOMAIN for
  everything else so the STB stays offline and hits the local GenieACS lab.

Uses Python standard library only.
"""

import argparse
import datetime
import socket
import struct
import sys
import threading

DHCP_MAGIC_COOKIE = b"\x63\x82\x53\x63"


def ts():
    return datetime.datetime.now().strftime("%H:%M:%S")


def log(msg):
    print(f"[{ts()}] {msg}", flush=True)


def mac_str(raw6):
    return ":".join(f"{b:02x}" for b in raw6[:6])


def parse_dhcp_options(data):
    opts = {}
    i = 0
    n = len(data)
    while i < n:
        code = data[i]
        i += 1
        if code == 0:
            continue
        if code == 255:
            break
        if i >= n:
            break
        length = data[i]
        i += 1
        val = data[i : i + length]
        i += length
        opts[code] = val
    return opts


def build_dhcp_reply(req_pkt, msg_type, host_ip, stb_ip, subnet="255.255.255.0", lease=3600):
    xid = req_pkt[4:8]
    flags = req_pkt[10:12]
    chaddr = req_pkt[28:44]

    yiaddr = socket.inet_aton(stb_ip)
    siaddr = socket.inet_aton(host_ip)
    zero4 = b"\x00\x00\x00\x00"

    header = struct.pack(
        "!BBBBIHH4s4s4s4s16s64s128s",
        2,          # op: BOOTREPLY
        1,          # htype: Ethernet
        6,          # hlen: 6
        0,          # hops
        struct.unpack("!I", xid)[0],
        0,          # secs
        struct.unpack("!H", flags)[0] | 0x8000,  # broadcast flag
        zero4,      # ciaddr
        yiaddr,     # yiaddr
        siaddr,     # siaddr
        zero4,      # giaddr
        chaddr,     # chaddr
        b"\x00" * 64,   # sname
        b"\x00" * 128,  # file
    )

    options = bytearray(DHCP_MAGIC_COOKIE)
    options += bytes([53, 1, msg_type])                     # DHCP Message Type
    options += bytes([54, 4]) + socket.inet_aton(host_ip)   # Server Identifier
    options += bytes([51, 4]) + struct.pack("!I", lease)    # Lease Time
    options += bytes([1, 4]) + socket.inet_aton(subnet)     # Subnet Mask
    options += bytes([3, 4]) + socket.inet_aton(host_ip)    # Router
    options += bytes([6, 4]) + socket.inet_aton(host_ip)    # DNS Server
    options += bytes([255])                                 # End

    return header + bytes(options)


def run_dhcp(host_ip, stb_ip, stop_event):
    sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    sock.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    sock.setsockopt(socket.SOL_SOCKET, socket.SO_BROADCAST, 1)
    try:
        sock.bind(("0.0.0.0", 67))
    except OSError as e:
        log(f"[DHCP] ERROR binding UDP 67: {e}")
        return
    sock.settimeout(1.0)
    log(f"[DHCP] Listening on 0.0.0.0:67 (offering {stb_ip}, gw/dns={host_ip})")

    while not stop_event.is_set():
        try:
            data, addr = sock.recvfrom(4096)
        except socket.timeout:
            continue
        except OSError:
            break

        if len(data) < 240 or data[0] != 1 or data[236:240] != DHCP_MAGIC_COOKIE:
            continue

        opts = parse_dhcp_options(data[240:])
        mtype = opts.get(53, b"\x00")[0]
        mac = mac_str(data[28:34])

        if mtype == 1:  # DHCPDISCOVER
            reply = build_dhcp_reply(data, 2, host_ip, stb_ip)
            sock.sendto(reply, ("255.255.255.255", 68))
            log(f"[DHCP] DISCOVER from {mac} -> OFFER {stb_ip}")
        elif mtype == 3:  # DHCPREQUEST
            reply = build_dhcp_reply(data, 5, host_ip, stb_ip)
            sock.sendto(reply, ("255.255.255.255", 68))
            log(f"[DHCP] REQUEST from {mac} -> ACK {stb_ip}")

    sock.close()


def parse_dns_qname(data, offset):
    labels = []
    pos = offset
    n = len(data)
    while pos < n:
        length = data[pos]
        pos += 1
        if length == 0:
            break
        if (length & 0xC0) == 0xC0:
            pos += 1
            break
        labels.append(data[pos : pos + length].decode("ascii", "replace"))
        pos += length
    return ".".join(labels), pos


def build_dns_reply(req, qname_end, qtype, qclass, answer_ip=None):
    tid = req[:2]
    req_flags = struct.unpack("!H", req[2:4])[0]
    rd = req_flags & 0x0100
    question = req[12 : qname_end + 4]

    if answer_ip and qtype == 1 and qclass == 1:
        # Standard response, no error (RCODE=0), 1 answer
        flags = 0x8180 | rd
        header = tid + struct.pack("!HHHHH", flags, 1, 1, 0, 0)
        # Name pointer to offset 12 (0xC00C), Type A (1), Class IN (1), TTL 60, RDLEN 4
        answer = struct.pack("!HHHIH", 0xC00C, 1, 1, 60, 4) + socket.inet_aton(answer_ip)
        return header + question + answer

    # NXDOMAIN (RCODE=3) so non-ACS queries fail fast without internet
    flags = 0x8183 | rd
    header = tid + struct.pack("!HHHHH", flags, 1, 0, 0, 0)
    return header + question


def run_dns(host_ip, target_domain, stop_event):
    sock = socket.socket(socket.AF_INET, socket.SOCK_DGRAM)
    sock.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    try:
        sock.bind((host_ip, 53))
    except OSError as e:
        log(f"[DNS] ERROR binding {host_ip}:53: {e}")
        return
    sock.settimeout(1.0)
    log(f"[DNS] Listening on {host_ip}:53 ({target_domain} -> {host_ip})")

    while not stop_event.is_set():
        try:
            data, addr = sock.recvfrom(2048)
        except socket.timeout:
            continue
        except OSError:
            break

        if len(data) < 17:
            continue

        try:
            qname, qend = parse_dns_qname(data, 12)
            if qend + 4 > len(data):
                continue
            qtype, qclass = struct.unpack("!HH", data[qend : qend + 4])
        except Exception:
            continue

        norm = qname.rstrip(".").lower()
        if norm == target_domain.lower() and qtype == 1:
            resp = build_dns_reply(data, qend, qtype, qclass, answer_ip=host_ip)
            log(f"[DNS] {addr[0]} A {norm} -> {host_ip}")
        else:
            resp = build_dns_reply(data, qend, qtype, qclass, answer_ip=None)

        try:
            sock.sendto(resp, addr)
        except OSError:
            pass

    sock.close()


def main():
    p = argparse.ArgumentParser(description="DHCP + DNS server for Direct Ethernet Jio STB unlock")
    p.add_argument("--host-ip", default="192.168.10.1", help="PC Ethernet IP (default: 192.168.10.1)")
    p.add_argument("--stb-ip", default="192.168.10.100", help="IP to lease to STB (default: 192.168.10.100)")
    p.add_argument("--domain", default="acs.oss.jio.com", help="ACS domain to redirect")
    args = p.parse_args()

    stop_event = threading.Event()
    t_dhcp = threading.Thread(target=run_dhcp, args=(args.host_ip, args.stb_ip, stop_event), daemon=True)
    t_dns = threading.Thread(target=run_dns, args=(args.host_ip, args.domain, stop_event), daemon=True)
    t_dhcp.start()
    t_dns.start()

    try:
        while t_dhcp.is_alive() or t_dns.is_alive():
            stop_event.wait(0.5)
    except KeyboardInterrupt:
        pass
    finally:
        stop_event.set()
        t_dhcp.join(timeout=2)
        t_dns.join(timeout=2)
        log("Stopped.")


if __name__ == "__main__":
    main()
