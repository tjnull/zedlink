"""Read-only route discovery and credential-free, bounded HTTPS diagnostics."""

import http.client
import ipaddress
import json
import re
import socket
import ssl
import subprocess
import time
import uuid
from urllib.parse import urlsplit


def private_address(value):
    address = ipaddress.ip_interface(value).ip
    ranges = ("10.0.0.0/8", "172.16.0.0/12", "192.168.0.0/16", "100.64.0.0/10", "fc00::/7")
    if not any(address in ipaddress.ip_network(network) for network in ranges):
        raise ValueError("provider address must be private")
    return str(address)


def netbird_address(status):
    if not isinstance(status, dict):
        return None, None
    management = status.get("management", {})
    if not isinstance(management, dict) or management.get("connected") is not True:
        return None, None
    if status.get("daemonStatus", "Connected") != "Connected":
        return None, None
    try:
        address = private_address(status.get("netbirdIp") or status.get("netbirdIpv6") or "")
    except ValueError:
        return None, None
    hostname = str(status.get("fqdn") or "").rstrip(".")
    if not re.fullmatch(r"[A-Za-z0-9](?:[A-Za-z0-9.-]{0,251}[A-Za-z0-9])?", hostname):
        hostname = None
    return address, hostname


def zerotier_address():
    """Suggest only an unambiguous address on an authorized private network."""
    try:
        networks = json.loads(subprocess.check_output(
            ["zerotier-cli", "-j", "listnetworks"], text=True, timeout=4,
            stderr=subprocess.DEVNULL))
    except (OSError, ValueError, subprocess.SubprocessError):
        return None
    if not isinstance(networks, list):
        return None
    candidates = [row for row in networks if isinstance(row, dict)
                  and row.get("status") == "OK" and row.get("type") == "PRIVATE"]
    if len(candidates) != 1 or not isinstance(candidates[0].get("assignedAddresses"), list):
        return None
    addresses = set()
    for value in candidates[0]["assignedAddresses"]:
        if isinstance(value, str):
            try:
                addresses.add(private_address(value))
            except ValueError:
                pass
    return addresses.pop() if len(addresses) == 1 else None


def wireguard_addresses():
    """Never use wg dump/showconf: those can disclose private keys."""
    try:
        interfaces = subprocess.check_output(
            ["wg", "show", "interfaces"], text=True, timeout=4,
            stderr=subprocess.DEVNULL).split()
        addresses = set()
        for interface in interfaces:
            if not re.fullmatch(r"[A-Za-z0-9_.-]{1,15}", interface):
                continue
            rows = json.loads(subprocess.check_output(
                ["ip", "-json", "address", "show", "dev", interface], text=True,
                timeout=4, stderr=subprocess.DEVNULL))
            for row in rows:
                for item in row.get("addr_info", []):
                    if item.get("scope") != "global":
                        continue
                    try:
                        addresses.add(private_address(item.get("local", "")))
                    except ValueError:
                        pass
        return sorted(addresses)
    except (OSError, ValueError, TypeError, AttributeError, subprocess.SubprocessError):
        return []


def format_host(host):
    return f"[{host}]" if ":" in host else host


def endpoint_check(route, expected=None, *, local_origin=False):
    """Check this exact origin only. No cookies, tokens, redirects, or retries."""
    result = {"host_ready": False, "phone_verified": False,
              "authorization_verified": False, "stream_verified": False, "checks": []}

    def report(check, status, detail):
        result["checks"].append(dict(check=check, status=status, detail=detail))

    try:
        parsed = urlsplit(route["url"])
        port = parsed.port or 443
    except ValueError:
        report("endpoint", "fail", "Invalid HTTPS origin or port")
        return result
    if (parsed.scheme != "https" or not parsed.hostname or parsed.username or parsed.password
            or parsed.path not in ("", "/") or parsed.query or parsed.fragment):
        report("endpoint", "fail", "Use a trusted HTTPS origin without a path, login, query or fragment")
        return result
    connection = None
    started = time.monotonic()
    try:
        context = ssl.create_default_context()
        if local_origin:
            # Test the same private hop as the connector, with its own certificate
            # name. Only connect to a numeric loopback address.
            host, _, local_port = route["bind"].rpartition(":")
            address = ipaddress.ip_address(host.strip("[]"))
            if not address.is_loopback:
                raise ValueError("invalid loopback listener")
            if route["kind"] == "proxy_tls":
                tls_name = route["origin_tls_name"]
            elif route.get("provider") == "ssh-local":
                tls_name = parsed.hostname
            else:
                raise ValueError("invalid local origin")
            connection = http.client.HTTPSConnection(parsed.hostname, port, timeout=5, context=context)
            with socket.create_connection((str(address), int(local_port)), timeout=5) as raw:
                connection.sock = context.wrap_socket(raw, server_hostname=tls_name)
        else:
            connection = http.client.HTTPSConnection(parsed.hostname, port, timeout=5, context=context)
            connection.connect()
        report("tls", "pass", "Endpoint is reachable with trusted TLS and a matching hostname")
        expires = ssl.cert_time_to_seconds(connection.sock.getpeercert()["notAfter"])
        days = max(0, int((expires - time.time()) // 86400))
        result.update(certificate_expires_at=expires, certificate_days_remaining=days)
        report("expiry", "warn" if days < 14 else "pass",
               f"Served certificate expires in {days} full days" if days else "Served certificate expires in under 24 hours")
        connection.request("GET", "/v1/gateway", headers={
            "Accept": "application/json", "User-Agent": "ZedLink-Connection-Check/1",
            "Cache-Control": "no-store"})
        response = connection.getresponse()
        if 300 <= response.status < 400 or response.status in (401, 403):
            report("frontend", "fail", "Proxy login or policy blocks discovery; complete browser Access login if configured. Redirects were not followed")
            return result
        if response.status != 200:
            report("https", "fail", "Endpoint did not serve gateway discovery; check proxy routing and gateway startup")
            return result
        body = response.read(16385)
        if len(body) > 16384:
            report("protocol", "fail", "Gateway discovery exceeded its size limit")
            return result
        try:
            discovery = json.loads(body)
            if (not isinstance(discovery, dict) or type(discovery.get("version")) is not int
                    or discovery["version"] != 1):
                raise ValueError("unsupported protocol")
            actual = str(uuid.UUID(discovery["gateway_id"]))
        except (ValueError, TypeError, KeyError, AttributeError, RecursionError):
            report("protocol", "fail", "Endpoint returned a login page or unsupported gateway response; check Access and the HTTPS origin")
            return result
        report("protocol", "pass", "Endpoint serves ZedLink protocol v1")
        if expected is None:
            report("identity", "unknown", "Local gateway identity unavailable; start the local gateway before verifying this route")
        elif actual != expected:
            report("identity", "fail", "Endpoint belongs to a different ZedLink gateway; no credentials sent")
        else:
            report("identity", "pass", "Gateway identity matches the local device store")
            result["host_ready"] = True
    except socket.gaierror:
        report("dns", "fail", "Hostname lookup failed; check the VPN DNS settings and hostname")
    except ssl.SSLError:
        report("tls", "fail", "TLS verification failed; check certificate trust, expiry and hostname")
    except (TimeoutError, OSError, http.client.HTTPException, ValueError):
        report("transport", "fail", "Gateway unreachable or response interrupted; check the selected VPN, route, listener and proxy")
    finally:
        result["elapsed_ms"] = round((time.monotonic() - started) * 1000)
        if connection:
            connection.close()
    return result
