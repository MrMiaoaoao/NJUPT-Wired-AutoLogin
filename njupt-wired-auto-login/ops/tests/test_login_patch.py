#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""Offline unit tests for Plan v4.1 minimal patch to njupt_autologin.py.

Pure stdlib unittest, 100% offline (mocked transport + optional loopback
127.0.0.1 HTTPServer), never reads real njupt_autologin.conf.
"""
import base64
import contextlib
import ctypes
import http.client
import http.server
import io
import json
import os
import socket
import ssl
import struct
import sys
import threading
import unittest
from unittest import mock
import urllib.error
import urllib.parse
import urllib.request

# Import patched njupt_autologin from parent repo root without writing bytecode.
sys.dont_write_bytecode = True
_REPO_ROOT = os.path.abspath(os.path.join(os.path.dirname(__file__), "..", ".."))
if _REPO_ROOT not in sys.path:
    sys.path.insert(0, _REPO_ROOT)

import njupt_autologin as mod  # noqa: E402


TEST_USER = "2025000001@njxy"
TEST_PASS = "TestSecret_Pw!987654"
TEST_MAC_RAW = "34-5A-60-CC-90-E2"
TEST_MAC_NORM = "345a60cc90e2"
TEST_IP = "10.130.229.8"
TEST_GATEWAY = "http://10.10.244.11:801/eportal/portal/login"
UPARI_UA = (
    "Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/537.36 "
    "(KHTML, like Gecko) Chrome/126.0.0.0 Safari/537.36"
)
FORBIDDEN_CRED_WORDS = ("账号", "密码", "运营商")
LEGACY_FIELDS = (
    "DDDDD", "upass", "R1", "R2", "R3", "R6",
    "para", "0MKKey", "buttonClicked", "err_flag", "err_msg",
)


class FakeResponse:
    """Minimal urllib response context manager for offline tests."""

    def __init__(self, body, status=200, url=""):
        self._body = body.encode("utf-8") if isinstance(body, str) else body
        self._status = status
        self._url = url

    def __enter__(self):
        return self

    def __exit__(self, exc_type, exc, tb):
        return False

    def getcode(self):
        return self._status

    def geturl(self):
        return self._url

    def read(self, n=-1):
        return self._body if n < 0 else self._body[:n]


class RecordingOpener:
    """Fake opener recording Request objects and serving queued responses/errors."""

    def __init__(self, responses):
        self._responses = list(responses)
        self.requests = []
        self.timeouts = []

    def open(self, req, timeout=None):
        self.requests.append(req)
        self.timeouts.append(timeout)
        if not self._responses:
            raise AssertionError("Unexpected extra HTTP request: %s" % req.full_url)
        item = self._responses.pop(0)
        if isinstance(item, BaseException):
            raise item
        return item


def make_load_config_body(code=1, data=None, wrapper="dr0001"):
    """Build a JSONP loadConfig response body."""
    if data is None:
        data = {
            "program_index": "PYeag41738164983",
            "page_index": "m0Q8D51738165129",
            "page_name": "宿舍有线",
            "login_method": 1,
            "rcn": "",
            "captcha_enable": 0,
            "en_md5": 0,
            "enable_r3": 0,
        }
    payload = json.dumps({"code": code, "msg": "ok", "data": data},
                         ensure_ascii=False)
    return "%s(%s)" % (wrapper, payload) if wrapper else payload


def pack_ipaddr_table(rows):
    """Pack a Windows MIB_IPADDRTABLE buffer for GetIpAddrTable mocking.

    rows: list of (ip_str, wtype_int) tuples.
    MIB_IPADDRROW (24 bytes): dwAddr(+0), dwIndex(+4), dwMask(+8),
    dwBCastAddr(+12), dwReasmSize(+16), unused1(+20), wType(+22).
    """
    parts = [struct.pack("<I", len(rows))]
    for idx, (ip_str, wtype) in enumerate(rows, start=1):
        dw_addr = struct.unpack("<I", socket.inet_aton(ip_str))[0]
        parts.append(struct.pack("<IIIIIHH", dw_addr, idx, 0x00FFFFFF, 1,
                                 65535, 0, wtype))
    return b"".join(parts)


class TestLoginPatchHappyPath(unittest.TestCase):
    """Valid loadConfig + login_plain_full protocol mapping tests."""

    def _run_happy(self, cfg_data, gateway=TEST_GATEWAY, mac=TEST_MAC_RAW,
                   code=1, expected_origin="http://10.10.244.11:801",
                   expected_port=801):
        opener = RecordingOpener([
            FakeResponse(make_load_config_body(code=code, data=cfg_data)),
            FakeResponse('dr1234({"result":1,"msg":"Portal协议认证成功！"})'),
        ])
        bound_ips = []
        resolve_args = []

        def fake_resolve(host, port, timeout=3):
            resolve_args.append((host, port, timeout))
            return TEST_IP

        def fake_opener(src_ip):
            bound_ips.append(src_ip)
            return opener

        stdout_buf = io.StringIO()
        with mock.patch.object(mod, "_resolve_campus_ip", side_effect=fake_resolve), \
             mock.patch.object(mod, "_bound_no_proxy_opener", side_effect=fake_opener), \
             contextlib.redirect_stdout(stdout_buf):
            ok, msg = mod.login(TEST_USER, TEST_PASS, gateway=gateway,
                                timeout=10, prefix=",0,", mac=mac)

        self.assertTrue(ok, msg)
        self.assertEqual(msg, "登录成功（新版 ePortal）")
        self.assertEqual(stdout_buf.getvalue(), "")
        self.assertNotIn(TEST_PASS, msg)
        self.assertEqual(bound_ips, [TEST_IP])
        self.assertEqual(resolve_args[0][1], expected_port)
        self.assertEqual(len(opener.requests), 2)

        # Verify loadConfig request
        cfg_req = opener.requests[0]
        cfg_split = urllib.parse.urlsplit(cfg_req.full_url)
        self.assertEqual(
            "%s://%s%s" % (cfg_split.scheme, cfg_split.netloc, cfg_split.path),
            expected_origin + "/eportal/portal/page/loadConfig",
        )
        cfg_q = urllib.parse.parse_qsl(cfg_split.query, keep_blank_values=True)
        cfg_keys = [k for k, _ in cfg_q]
        self.assertEqual(cfg_keys, [
            "program_index", "wlan_vlan_id", "wlan_user_ip", "wlan_user_ipv6",
            "wlan_user_ssid", "wlan_user_areaid", "wlan_ac_ip",
            "wlan_ap_mac", "gw_id", "callback", "v", "lang",
        ])
        cfg_map = dict(cfg_q)
        self.assertEqual(cfg_map["program_index"], "")
        self.assertEqual(cfg_map["wlan_vlan_id"], "0")
        self.assertEqual(
            cfg_map["wlan_user_ip"],
            base64.b64encode(TEST_IP.encode("ascii")).decode("ascii"),
        )
        self.assertEqual(cfg_map["wlan_ap_mac"], "000000000000")
        self.assertEqual(cfg_map["gw_id"], "000000000000")
        self.assertEqual(cfg_map["callback"], "dr_cfg")
        self.assertEqual(cfg_map["lang"], "zh")
        self.assertTrue(500 <= int(cfg_map["v"]) <= 9999)
        self.assertEqual(cfg_req.get_header("User-agent"), UPARI_UA)
        self.assertEqual(cfg_req.get_header("Accept-encoding"), "identity")
        self.assertEqual(cfg_req.get_header("Referer"), expected_origin + "/")

        # Verify login request (24 params in exact Upari order + dual lang)
        login_req = opener.requests[1]
        login_split = urllib.parse.urlsplit(login_req.full_url)
        self.assertEqual(
            "%s://%s%s" % (login_split.scheme, login_split.netloc, login_split.path),
            expected_origin + "/eportal/portal/login",
        )
        login_q = urllib.parse.parse_qsl(login_split.query, keep_blank_values=True)
        self.assertEqual(len(login_q), 24)
        self.assertEqual([k for k, _ in login_q], [
            "callback", "login_method", "user_account", "user_password",
            "wlan_user_ip", "wlan_user_ipv6", "wlan_user_mac", "wlan_vlan_id",
            "wlan_ac_ip", "wlan_ac_name", "authex_enable", "jsVersion",
            "terminal_type", "lang", "user_agent", "enable_r3", "mac_type",
            "rcn", "operate", "business_type", "program_index", "page_index",
            "v", "lang",
        ])
        self.assertEqual(login_q[13], ("lang", "zh-cn"))
        self.assertEqual(login_q[23], ("lang", "zh"))

        q_first = {}
        for k, v in login_q:
            q_first.setdefault(k, v)
        self.assertRegex(q_first["callback"], r"^dr\d{3,4}$")
        self.assertTrue(500 <= int(q_first["callback"][2:]) <= 9999)
        self.assertEqual(q_first["login_method"], "1")
        self.assertEqual(q_first["user_account"], ",0," + TEST_USER)
        self.assertEqual(q_first["user_password"], TEST_PASS)
        self.assertEqual(q_first["wlan_user_ip"], TEST_IP)
        self.assertEqual(q_first["wlan_user_ipv6"], "")
        self.assertEqual(q_first["wlan_user_mac"], TEST_MAC_NORM)
        self.assertEqual(q_first["wlan_vlan_id"], "0")
        self.assertEqual(q_first["wlan_ac_ip"], "")
        self.assertEqual(q_first["wlan_ac_name"], "")
        self.assertEqual(q_first["authex_enable"], "")
        self.assertEqual(q_first["jsVersion"], "4.5")
        self.assertEqual(q_first["terminal_type"], "1")
        self.assertEqual(q_first["user_agent"], UPARI_UA)
        self.assertEqual(q_first["enable_r3"], "0")
        self.assertEqual(q_first["mac_type"], "0")
        self.assertEqual(q_first["rcn"], cfg_data["rcn"])
        self.assertEqual(q_first["operate"], "portal_login")
        self.assertEqual(q_first["business_type"], "1")
        self.assertEqual(q_first["program_index"], cfg_data["program_index"])
        self.assertEqual(q_first["page_index"], cfg_data["page_index"])
        self.assertTrue(500 <= int(q_first["v"]) <= 9999)

        # Headers consistency & no legacy fields
        self.assertEqual(login_req.get_header("User-agent"), UPARI_UA)
        self.assertEqual(login_req.get_header("User-agent"), q_first["user_agent"])
        self.assertEqual(login_req.get_header("Accept-encoding"), "identity")
        self.assertEqual(login_req.get_header("Referer"), expected_origin + "/")
        all_keys = {k for k, _ in login_q}
        for legacy in LEGACY_FIELDS:
            self.assertNotIn(legacy, all_keys)

    def test_happy_path_empty_rcn_and_int_flags(self):
        self._run_happy({
            "program_index": "PYeag41738164983",
            "page_index": "m0Q8D51738165129",
            "rcn": "",
            "captcha_enable": 0,
            "en_md5": 0,
            "enable_r3": 0,
        }, code=1)

    def test_happy_path_nonempty_rcn_and_str_flags(self):
        self._run_happy({
            "program_index": "PROG_999",
            "page_index": "PAGE_888",
            "rcn": "rcn_token_xyz",
            "captcha_enable": "0",
            "en_md5": "0",
            "enable_r3": "0",
        }, code="1", mac="34:5a:60:cc:90:e2")

    def test_portless_http_and_https_origins(self):
        cfg = {
            "program_index": "P1",
            "page_index": "G1",
            "rcn": "",
            "captcha_enable": 0,
            "en_md5": 0,
            "enable_r3": 0,
        }
        self._run_happy(
            cfg,
            gateway="http://10.10.244.11/eportal/portal/login",
            expected_origin="http://10.10.244.11",
            expected_port=80,
        )
        self._run_happy(
            cfg,
            gateway="https://p.njupt.edu.cn/eportal/portal/login",
            expected_origin="https://p.njupt.edu.cn",
            expected_port=443,
        )


class TestLoadConfigFailClosed(unittest.TestCase):
    """Every loadConfig error must fail closed before sending any credentials."""

    def _assert_fail_closed(self, response_or_exc, expected_substring=None):
        opener = RecordingOpener([response_or_exc])
        stdout_buf = io.StringIO()
        with mock.patch.object(mod, "_resolve_campus_ip", return_value=TEST_IP), \
             mock.patch.object(mod, "_bound_no_proxy_opener", return_value=opener), \
             contextlib.redirect_stdout(stdout_buf):
            ok, msg = mod.login(TEST_USER, TEST_PASS, gateway=TEST_GATEWAY,
                                mac=TEST_MAC_RAW)

        self.assertFalse(ok)
        # Only 1 request (loadConfig); login request MUST NOT be sent.
        self.assertEqual(len(opener.requests), 1)
        self.assertIn("/eportal/portal/page/loadConfig", opener.requests[0].full_url)
        self.assertNotIn(TEST_PASS, opener.requests[0].full_url)
        # Error message and stdout safety checks (P1-1)
        self.assertEqual(stdout_buf.getvalue(), "")
        self.assertNotIn(TEST_PASS, msg)
        self.assertNotIn("user_password", msg)
        self.assertNotIn("?secret", msg)
        self.assertNotIn("secret=abc", msg)
        self.assertNotIn("?a=1", msg)
        self.assertNotIn("\n", msg)
        self.assertNotIn("\r", msg)
        for word in FORBIDDEN_CRED_WORDS:
            self.assertNotIn(word, msg, "Forbidden keyword %r in %r" % (word, msg))
        if expected_substring:
            self.assertIn(expected_substring, msg)
        return msg

    def test_http_and_network_errors(self):
        self._assert_fail_closed(
            urllib.error.HTTPError(
                TEST_GATEWAY, 502, "Bad Gateway", {}, None),
            "HTTP 502",
        )
        self._assert_fail_closed(FakeResponse("ok", status=204), "HTTP 204")
        self._assert_fail_closed(
            urllib.error.URLError(
                "fail http://10.10.244.11:801/x?secret=abc"),
            "门户配置请求失败",
        )
        # Even if OS exception text contains credential keywords, sanitize it.
        self._assert_fail_closed(
            OSError("账号密码运营商异常"),
            "OSError",
        )

    def test_invalid_jsonp_and_non_dict_top_level(self):
        self._assert_fail_closed(FakeResponse("<html>not json</html>"), "解析失败")
        self._assert_fail_closed(FakeResponse("dr0001([1,2,3])"), "解析失败")
        self._assert_fail_closed(FakeResponse('"just a string"'), "解析失败")

    def test_code_strict_int_or_str_one_only(self):
        bad_codes = [
            0, "0", 2, None, True, False, 1.0, 0.0, [], {},
            "账号密码运营商\n登录: 登录成功",
            "http://10.10.244.11:801/eportal?a=1",
        ]
        for bad in bad_codes:
            with self.subTest(code=bad):
                msg = self._assert_fail_closed(
                    FakeResponse(make_load_config_body(code=bad)),
                    "门户配置异常: code=",
                )
                self.assertNotIn("登录成功", msg)
                self.assertNotIn("http://", msg)
                self.assertNotIn("https://", msg)

    def test_data_missing_or_non_dict(self):
        for body in (
            'dr0001({"code":1})',
            'dr0001({"code":1,"data":null})',
            'dr0001({"code":1,"data":[]})',
            'dr0001({"code":1,"data":"bad"})',
        ):
            with self.subTest(body=body):
                self._assert_fail_closed(FakeResponse(body), "缺少 data 对象")

    def test_program_index_page_index_rcn_fail_closed_with_static_messages(self):
        base = {
            "program_index": "P1",
            "page_index": "G1",
            "rcn": "",
            "captcha_enable": 0,
            "en_md5": 0,
            "enable_r3": 0,
        }
        # program_index and page_index must exist, be str, and strip non-empty
        for field in ("program_index", "page_index"):
            for bad in ("__MISSING__", "", "   \t ", None, 123, True, []):
                data = dict(base)
                if bad == "__MISSING__":
                    data.pop(field)
                else:
                    data[field] = bad
                with self.subTest(field=field, bad=bad):
                    msg = self._assert_fail_closed(
                        FakeResponse(make_load_config_body(data=data))
                    )
                    self.assertEqual(msg, "门户配置缺少有效字段: %s" % field)

        # rcn must exist and be str ("" is valid, non-str or missing rejected)
        for bad in ("__MISSING__", None, 0, False, 1.0, [], {}):
            data = dict(base)
            if bad == "__MISSING__":
                data.pop("rcn")
            else:
                data["rcn"] = bad
            with self.subTest(field="rcn", bad=bad):
                msg = self._assert_fail_closed(
                    FakeResponse(make_load_config_body(data=data))
                )
                self.assertEqual(msg, "门户配置缺少有效字段: rcn")

    def test_plain_mode_flags_reject_bool_float_missing_nonzero_and_adversarial(self):
        base = {
            "program_index": "P1",
            "page_index": "G1",
            "rcn": "",
            "captcha_enable": 0,
            "en_md5": 0,
            "enable_r3": 0,
        }
        bad_vals = [
            "__MISSING__", False, True, 0.0, 1.0, 1, "1", -1, None, "",
            [], {}, "密码账号运营商\r\n登录: 登录成功",
        ]
        for field in ("captcha_enable", "en_md5", "enable_r3"):
            for bad in bad_vals:
                data = dict(base)
                if bad == "__MISSING__":
                    data.pop(field)
                else:
                    data[field] = bad
                with self.subTest(field=field, bad=bad):
                    msg = self._assert_fail_closed(
                        FakeResponse(make_load_config_body(data=data)),
                        "门户配置不支持当前明文模式: %s=" % field,
                    )
                    self.assertNotIn("登录成功", msg)


class TestMacValidation(unittest.TestCase):
    """MAC normalization and fail-closed validation tests."""

    def test_valid_mac_variants(self):
        self.assertEqual(mod._normalize_mac("34:5A:60:CC:90:E2"), "345a60cc90e2")
        self.assertEqual(mod._normalize_mac("34-5A-60-CC-90-E2"), "345a60cc90e2")
        self.assertEqual(mod._normalize_mac(" 345A60CC90E2 "), "345a60cc90e2")
        self.assertEqual(mod._normalize_mac("000000000000"), "000000000000")

    def test_invalid_mac_fails_closed_without_any_network_call(self):
        for bad_mac in ("", None, 12345, "345A60CC90E", "345A60CC90E21",
                        "345G60CC90E2", "not-a-mac"):
            with self.subTest(mac=bad_mac):
                with mock.patch.object(mod, "_resolve_campus_ip") as m_ip, \
                     mock.patch.object(mod, "_bound_no_proxy_opener") as m_op:
                    ok, msg = mod.login(TEST_USER, TEST_PASS, mac=bad_mac)
                self.assertFalse(ok)
                self.assertEqual(msg, "终端 MAC 配置无效")
                m_ip.assert_not_called()
                m_op.assert_not_called()
                for word in FORBIDDEN_CRED_WORDS:
                    self.assertNotIn(word, msg)


class TestTunFallbackAndIpTable(unittest.TestCase):
    """P1-2 GetIpAddrTable safety and FlClash TUN 10.x fallback tests."""

    def test_win_ipv4_addrs_returns_empty_on_non_windows(self):
        with mock.patch.object(mod.sys, "platform", "linux"):
            self.assertEqual(mod._win_ipv4_addrs(), [])

    def test_win_ipv4_addrs_parsing_filtering_dedup_and_retry(self):
        # Rows include active 10.x, disconnected 10.x, deleted 10.x, 0.0.0.0,
        # duplicate active 10.x, and TUN 28.0.0.1.
        table_bytes = pack_ipaddr_table([
            ("0.0.0.0", 0x0001),
            ("10.130.229.8", 0x0005),      # PRIMARY | DYNAMIC -> keep
            ("10.99.0.1", 0x0008),         # DISCONNECTED -> skip
            ("10.99.0.2", 0x0040),         # DELETED -> skip
            ("10.99.0.3", 0x0049),         # DISCONNECTED | DELETED -> skip
            ("10.130.229.8", 0x0001),      # duplicate -> skip
            ("28.0.0.1", 0x0001),          # keep
        ])

        calls = []

        class FakeGetIpAddrTable:
            argtypes = None
            restype = None

            def __call__(self, buf, size_ptr, b_order):
                calls.append((buf is not None, size_ptr._obj.value))
                if buf is None:
                    size_ptr._obj.value = 32  # initial smaller size
                    return 122
                if len(calls) == 2:
                    # Simulate table growth requiring 2nd bounded retry
                    size_ptr._obj.value = len(table_bytes)
                    return 122
                ctypes.memmove(buf, table_bytes, len(table_bytes))
                size_ptr._obj.value = len(table_bytes)
                return 0

        fake_fn = FakeGetIpAddrTable()
        fake_windll = mock.MagicMock()
        fake_windll.iphlpapi.GetIpAddrTable = fake_fn

        with mock.patch.object(mod.sys, "platform", "win32"), \
             mock.patch.object(mod.ctypes, "windll", fake_windll, create=True):
            addrs = mod._win_ipv4_addrs()

        self.assertEqual(addrs, ["10.130.229.8", "28.0.0.1"])
        self.assertEqual(fake_fn.argtypes, [
            ctypes.c_void_p, ctypes.POINTER(ctypes.c_ulong), ctypes.c_bool
        ])
        self.assertEqual(fake_fn.restype, ctypes.c_ulong)
        self.assertEqual(len(calls), 3)

    def test_win_ipv4_addrs_rejects_truncated_buffer_and_excess_retries(self):
        # Count claims 10 rows (244 bytes) in a 28-byte buffer -> must return []
        bad_buf = struct.pack("<I", 10) + b"\x00" * 24

        class TruncatedFn:
            argtypes = None
            restype = None

            def __call__(self, buf, size_ptr, b_order):
                if buf is None:
                    size_ptr._obj.value = len(bad_buf)
                    return 122
                ctypes.memmove(buf, bad_buf, len(bad_buf))
                size_ptr._obj.value = len(bad_buf)
                return 0

        fake_windll = mock.MagicMock()
        fake_windll.iphlpapi.GetIpAddrTable = TruncatedFn()
        with mock.patch.object(mod.sys, "platform", "win32"), \
             mock.patch.object(mod.ctypes, "windll", fake_windll, create=True):
            self.assertEqual(mod._win_ipv4_addrs(), [])

        # Always returns ERROR_INSUFFICIENT_BUFFER (122) -> bounded to 2 retries
        retry_calls = []

        class Always122Fn:
            argtypes = None
            restype = None

            def __call__(self, buf, size_ptr, b_order):
                retry_calls.append(buf is not None)
                size_ptr._obj.value = 64
                return 122

        fake_windll.iphlpapi.GetIpAddrTable = Always122Fn()
        with mock.patch.object(mod.sys, "platform", "win32"), \
             mock.patch.object(mod.ctypes, "windll", fake_windll, create=True):
            self.assertEqual(mod._win_ipv4_addrs(), [])
        self.assertEqual(len(retry_calls), 3)  # 1 size query + 2 bounded retries

    def test_resolve_campus_ip_tun_fallback_picks_first_reachable_10x(self):
        tried = []
        closed = []

        class DummySock:
            def __enter__(self):
                return self

            def __exit__(self, *args):
                closed.append(True)
                return False

        def fake_conn(addr, timeout=None, source_address=None):
            tried.append((addr, timeout, source_address))
            if source_address == ("10.0.0.5", 0):
                raise OSError("unreachable")
            return DummySock()

        with mock.patch.object(mod, "_local_ip", return_value="28.0.0.1"), \
             mock.patch.object(mod, "_win_ipv4_addrs",
                               return_value=["28.0.0.1", "10.0.0.5", "10.130.229.8"]), \
             mock.patch.object(mod.socket, "create_connection", side_effect=fake_conn):
            ip = mod._resolve_campus_ip("10.10.244.11", 801, timeout=10)

        self.assertEqual(ip, "10.130.229.8")
        self.assertEqual(tried, [
            (("10.10.244.11", 801), 3, ("10.0.0.5", 0)),
            (("10.10.244.11", 801), 3, ("10.130.229.8", 0)),
        ])
        self.assertEqual(closed, [True])

    def test_resolve_campus_ip_all_10x_unreachable_fails_closed(self):
        with mock.patch.object(mod, "_local_ip", return_value="28.0.0.1"), \
             mock.patch.object(mod, "_win_ipv4_addrs",
                               return_value=["28.0.0.1", "10.0.0.5"]), \
             mock.patch.object(mod.socket, "create_connection",
                               side_effect=OSError("timed out")), \
             mock.patch.object(mod, "_bound_no_proxy_opener") as m_op:
            ok, msg = mod.login(TEST_USER, TEST_PASS, gateway=TEST_GATEWAY,
                                mac=TEST_MAC_RAW)

        self.assertFalse(ok)
        self.assertEqual(msg, "无法确定本机校园网 IP（当前默认路由可能指向虚拟网卡）")
        m_op.assert_not_called()
        for word in FORBIDDEN_CRED_WORDS:
            self.assertNotIn(word, msg)

    def test_non_10_gateway_uses_original_fail_closed_without_win_table(self):
        for bad_ip in ("", "0.0.0.0"):
            with self.subTest(bad_ip=bad_ip):
                with mock.patch.object(mod, "_local_ip", return_value=bad_ip), \
                     mock.patch.object(mod, "_win_ipv4_addrs") as m_win, \
                     mock.patch.object(mod, "_bound_no_proxy_opener") as m_op:
                    ok, msg = mod.login(
                        TEST_USER, TEST_PASS,
                        gateway="https://p.njupt.edu.cn/eportal/portal/login",
                        mac=TEST_MAC_RAW,
                    )
                self.assertFalse(ok)
                self.assertEqual(msg, "无法确定本机校园网 IP（请确认网线已连接）")
                m_win.assert_not_called()
                m_op.assert_not_called()


class TestBoundHandlersAndLoopback(unittest.TestCase):
    """P2-3 source_address and TLS context forwarding + loopback HTTP test."""

    def test_bound_http_handler_forwards_source_address(self):
        handler = mod._BoundHTTPHandler(TEST_IP)
        req = urllib.request.Request("http://10.10.244.11:801/test")
        with mock.patch.object(handler, "do_open", return_value="RESP") as m_do:
            res = handler.http_open(req)
        self.assertEqual(res, "RESP")
        m_do.assert_called_once_with(
            http.client.HTTPConnection, req, source_address=(TEST_IP, 0)
        )

    def test_bound_https_handler_forwards_source_address_and_context(self):
        ctx = ssl.create_default_context()
        handler = mod._BoundHTTPSHandler(TEST_IP, context=ctx)
        req = urllib.request.Request("https://p.njupt.edu.cn/test")
        with mock.patch.object(handler, "do_open", return_value="RESP_TLS") as m_do:
            res = handler.https_open(req)
        self.assertEqual(res, "RESP_TLS")
        m_do.assert_called_once_with(
            http.client.HTTPSConnection, req,
            context=ctx, source_address=(TEST_IP, 0),
        )

    def test_bound_no_proxy_opener_replaces_default_handlers(self):
        opener = mod._bound_no_proxy_opener(TEST_IP)
        http_handlers = [
            h for h in opener.handlers
            if isinstance(h, urllib.request.HTTPHandler)
        ]
        https_handlers = [
            h for h in opener.handlers
            if isinstance(h, urllib.request.HTTPSHandler)
        ]
        proxy_handlers = [
            h for h in opener.handlers
            if isinstance(h, urllib.request.ProxyHandler)
        ]
        self.assertEqual(len(http_handlers), 1)
        self.assertIsInstance(http_handlers[0], mod._BoundHTTPHandler)
        self.assertEqual(http_handlers[0]._source_address, (TEST_IP, 0))
        self.assertEqual(len(https_handlers), 1)
        self.assertIsInstance(https_handlers[0], mod._BoundHTTPSHandler)
        self.assertEqual(https_handlers[0]._source_address, (TEST_IP, 0))
        # ProxyHandler({}) registers zero proxy handlers, completely disabling
        # system/registry proxies in OpenerDirector.
        self.assertEqual(len(proxy_handlers), 0)

    def test_loopback_end_to_end_login_with_real_bound_opener(self):
        received = []

        class Handler(http.server.BaseHTTPRequestHandler):
            def do_GET(self):
                received.append((self.path, dict(self.headers)))
                if self.path.startswith("/eportal/portal/page/loadConfig"):
                    body = make_load_config_body().encode("utf-8")
                elif self.path.startswith("/eportal/portal/login"):
                    body = 'dr5555({"result":1,"msg":"ok"})'.encode("utf-8")
                else:
                    self.send_response(404)
                    self.end_headers()
                    return
                self.send_response(200)
                self.send_header("Content-Type", "text/javascript; charset=utf-8")
                self.send_header("Content-Length", str(len(body)))
                self.end_headers()
                self.wfile.write(body)

            def log_message(self, format, *args):
                pass

        server = http.server.HTTPServer(("127.0.0.1", 0), Handler)
        port = server.server_address[1]
        thread = threading.Thread(target=server.serve_forever, daemon=True)
        thread.start()
        try:
            gw = "http://127.0.0.1:%d/eportal/portal/login" % port
            with mock.patch.object(mod, "_local_ip", return_value="127.0.0.1"):
                ok, msg = mod.login(TEST_USER, TEST_PASS, gateway=gw,
                                    timeout=5, mac=TEST_MAC_RAW)
        finally:
            server.shutdown()
            server.server_close()

        self.assertTrue(ok, msg)
        self.assertEqual(msg, "登录成功（新版 ePortal）")
        self.assertEqual(len(received), 2)
        self.assertTrue(received[0][0].startswith("/eportal/portal/page/loadConfig?"))
        self.assertTrue(received[1][0].startswith("/eportal/portal/login?"))


class TestLoginResponseClassificationAndRegression(unittest.TestCase):
    """Login response handling, secret non-leakage, and untouched functions."""

    def _login_with_resp(self, login_resp):
        opener = RecordingOpener([
            FakeResponse(make_load_config_body()),
            login_resp,
        ])
        stdout_buf = io.StringIO()
        with mock.patch.object(mod, "_resolve_campus_ip", return_value=TEST_IP), \
             mock.patch.object(mod, "_bound_no_proxy_opener", return_value=opener), \
             contextlib.redirect_stdout(stdout_buf):
            ok, msg = mod.login(TEST_USER, TEST_PASS, gateway=TEST_GATEWAY,
                                mac=TEST_MAC_RAW)
        self.assertEqual(stdout_buf.getvalue(), "")
        self.assertNotIn(TEST_PASS, msg)
        self.assertNotIn("user_password", msg)
        return ok, msg

    def test_result_success_variants(self):
        for val in (1, "1", "ok", True):
            with self.subTest(result=val):
                body = "dr999(%s)" % json.dumps({"result": val})
                ok, msg = self._login_with_resp(FakeResponse(body))
                self.assertTrue(ok)
                self.assertEqual(msg, "登录成功（新版 ePortal）")

    def test_already_online_variants(self):
        for payload in (
            {"result": 0, "ret_code": 2, "msg": "AC999"},
            {"result": 0, "ret_code": "2", "msg": ""},
            {"result": 0, "ret_code": 1, "msg": "终端已经在线"},
        ):
            with self.subTest(payload=payload):
                ok, msg = self._login_with_resp(
                    FakeResponse("dr999(%s)" % json.dumps(payload))
                )
                self.assertTrue(ok)
                self.assertEqual(msg, "终端 IP 已在线")

    def test_login_failure_and_credential_passthrough(self):
        ok, msg = self._login_with_resp(
            FakeResponse('dr999({"result":0,"ret_code":1,"msg":"认证出现异常！"})')
        )
        self.assertFalse(ok)
        self.assertEqual(msg, "登录失败: 认证出现异常！")

        ok, msg = self._login_with_resp(
            FakeResponse('dr999({"result":0,"ret_code":1,"msg":"密码错误"})')
        )
        self.assertFalse(ok)
        self.assertEqual(msg, "登录失败: 密码错误")

    def test_login_network_exception_redacts_password_url(self):
        exc = urllib.error.URLError(
            "conn failed for http://10.10.244.11:801/eportal/portal/login"
            "?user_password=%s&v=1234" % TEST_PASS
        )
        ok, msg = self._login_with_resp(exc)
        self.assertFalse(ok)
        self.assertIn("请求失败:", msg)
        self.assertNotIn(TEST_PASS, msg)
        self.assertNotIn("user_password", msg)

    def test_untouched_safe_err_api_url_probe_and_main_cli(self):
        # _safe_err
        redacted = mod._safe_err(
            RuntimeError("err http://10.10.244.11:801/login?user_password=secret")
        )
        self.assertNotIn("secret", redacted)
        self.assertIn("?…", redacted)
        self.assertEqual(
            mod._safe_err(urllib.error.HTTPError(TEST_GATEWAY, 503, "err", {}, None)),
            "HTTP 503",
        )

        # _api_url
        self.assertEqual(
            mod._api_url("http://10.10.244.11:801/eportal/?c=ACSetting&a=Login"),
            "http://10.10.244.11:801/eportal/portal/login",
        )

        # probe_network offline / online / need_login
        with mock.patch.object(mod, "_link_up", return_value=False):
            st, _ = mod.probe_network()
            self.assertEqual(st, "offline")

        with mock.patch.object(mod, "_link_up", return_value=True), \
             mock.patch.object(mod, "_no_proxy_opener",
                               return_value=RecordingOpener([FakeResponse("", status=204, url="http://www.baidu.com/generate_204")])):
            st, _ = mod.probe_network()
            self.assertEqual(st, "online")

        with mock.patch.object(mod, "_link_up", return_value=True), \
             mock.patch.object(mod, "_no_proxy_opener",
                               return_value=RecordingOpener([FakeResponse("<script>location.href='http://10.10.244.11/a79.htm'</script>", status=200, url="http://www.baidu.com/generate_204")])):
            st, _ = mod.probe_network()
            self.assertEqual(st, "need_login")

        # main() --test CLI (never reads real .conf)
        out = io.StringIO()
        with mock.patch.object(mod, "load_conf", return_value={"user": "u1", "password": "p1"}), \
             mock.patch.object(mod, "probe_network", return_value=("online", "ok")), \
             mock.patch.object(mod.sys, "argv", ["njupt_autologin.py", "--test"]), \
             contextlib.redirect_stdout(out):
            rc = mod.main()
        self.assertEqual(rc, 0)
        self.assertIn("在线:", out.getvalue())

        out2 = io.StringIO()
        with mock.patch.object(mod, "load_conf", return_value={"user": "u1", "password": "p1"}), \
             mock.patch.object(mod, "probe_network", return_value=("need_login", "captive")), \
             mock.patch.object(mod.sys, "argv", ["njupt_autologin.py", "--test"]), \
             contextlib.redirect_stdout(out2):
            rc2 = mod.main()
        self.assertEqual(rc2, 1)
        self.assertIn("链路通·未认证:", out2.getvalue())


if __name__ == "__main__":
    unittest.main(verbosity=2)
