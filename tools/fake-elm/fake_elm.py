"""A minimal ELM327 over TCP, enough to exercise readiness and the ported PIDs.

Answers headers-on, spaces-off, like the app configures a real adapter. Only one ECU (7E8).
Deliberately small and separate from the reference engine's simulator so nothing there is touched.
"""
import argparse, random, socketserver, time

# PIDs this fake vehicle claims. A petrol car with two oxygen sensors, boost and a few of the
# later multi-field PIDs, so the grouped poll and the gated fields both get exercised.
SUPPORTED = {0x01, 0x04, 0x05, 0x0B, 0x0C, 0x0D, 0x0E, 0x0F, 0x10, 0x11, 0x14, 0x15,
             0x1C, 0x41, 0x42, 0x51, 0x66, 0x70, 0x72, 0x7C, 0x9D}

def bitmap(base):
    bits = 0
    for pid in SUPPORTED:
        if base < pid <= base + 0x20:
            bits |= 1 << (31 - (pid - base - 1))
    if any(p > base + 0x20 for p in SUPPORTED):
        bits |= 1
    return f"{bits:08X}"

def value(pid):
    r = random.random()
    if pid == 0x01: return "0007E504"            # MIL off, 0 faults, petrol, evap still running
    if pid == 0x41: return "0007E544"            # this cycle: evap and O2 heater not done
    if pid == 0x04: return f"{int(40+r*60):02X}"
    if pid == 0x05: return f"{int(90+r*10)+40:02X}"
    if pid == 0x0B: return f"{int(30+r*60):02X}"
    if pid == 0x0C: return f"{int(800+r*3000)*4:04X}"
    if pid == 0x0D: return f"{int(r*120):02X}"
    if pid == 0x0E: return f"{int((10+r*20+64)*2):02X}"
    if pid == 0x0F: return f"{int(25+r*10)+40:02X}"
    if pid == 0x10: return f"{int((5+r*40)*100):04X}"
    if pid == 0x11: return f"{int(r*255):02X}"
    if pid == 0x14: return f"{int(r*200):02X}80"   # voltage + trim
    if pid == 0x15: return f"{int(r*200):02X}FF"   # second sensor: not used in trim
    if pid == 0x1C: return "06"
    if pid == 0x42: return f"{int(13800+r*600):04X}"
    if pid == 0x51: return "01"
    if pid == 0x66: return "03" + f"{int(20*32):04X}" + f"{int(19*32):04X}"   # both MAF sensors
    if pid == 0x70: return "01" + f"{int(120/0.03125):04X}" + "0000" + "00"   # only commanded
    if pid == 0x72: return "03" + f"{int(r*255):02X}" + f"{int(r*255):02X}"
    if pid == 0x7C: return "01" + f"{int((250+40)*10):04X}" + "0000"          # inlet only
    if pid == 0x9D: return f"{int(1.5/0.02):04X}" + f"{int(1.4/0.02):04X}"
    return None

def vin_frames(vin: str, truncate: bool) -> list[str]:
    """Mode 09 02 as a real ELM327 prints it with headers on and spaces off.

    The VIN does not fit in one CAN frame, so it arrives as a first frame carrying the total length and
    six bytes, then consecutive frames of seven. Reassembling that is the thing cheap adapters fail, so
    the fake has to produce the real shape or the test proves nothing.
    """
    payload = bytes([0x49, 0x02, 0x01]) + vin.encode()
    first = f"7E810{len(payload):02X}" + payload[:6].hex().upper()
    if truncate:
        return [first]            # what a clone that cannot do flow control leaves you with
    lines = [first]
    rest, n = payload[6:], 1
    while rest:
        chunk, rest = rest[:7], rest[7:]
        lines.append(f"7E82{n}" + chunk.ljust(7, b"\x00").hex().upper())
        n += 1
    return lines


class Handler(socketserver.StreamRequestHandler):
    targeted_header = None

    def handle(self):
        buf = b""
        while True:
            try:
                chunk = self.request.recv(256)
            except OSError:
                return
            if not chunk:
                return
            buf += chunk
            while b"\r" in buf:
                line, buf = buf.split(b"\r", 1)
                cmd = line.decode(errors="replace").strip().upper().replace(" ", "")
                self.reply(cmd)

    def send(self, *lines):
        if OPTS.slow_ms:
            time.sleep(OPTS.slow_ms / 1000)
        self.request.sendall(("\r".join(lines) + "\r\r>").encode())

    def reply(self, cmd):
        if not cmd:
            return
        if cmd.startswith("AT"):
            if cmd == "ATZ":    return self.send(OPTS.banner)
            if cmd == "ATI":    return self.send(OPTS.banner)
            if cmd == "ATRV":   return self.send("13.9V")
            if cmd == "ATDPN":  return self.send("6")
            if cmd == "ATDP":   return self.send("ISO 15765-4 (CAN 11/500)")
            if cmd.startswith("ATSH"):
                self.targeted_header = None if cmd[4:] == "7DF" else cmd[4:]
                return self.send("OK")
            if cmd == "ATAR":
                self.targeted_header = None
                return self.send("OK")
            if cmd.startswith("ATCRA") and OPTS.no_targeted:
                return self.send("?")
            return self.send("OK")
        try:
            data = bytes.fromhex(cmd)
        except ValueError:
            return self.send("?")
        if not data:
            return self.send("?")
        # A clone that cannot be pointed at one ECU: it took the header but answers nothing after it.
        if OPTS.no_targeted and self.targeted_header:
            return self.send("NO DATA")
        if OPTS.drop and random.random() < OPTS.drop:
            return self.send("NO DATA")

        if data[0] == 0x01:
            pid = data[1]
            if pid % 0x20 == 0:
                return self.send(f"7E806 41{pid:02X}{bitmap(pid)}")
            if pid in SUPPORTED and (v := value(pid)) is not None:
                payload = f"41{pid:02X}{v}"
                return self.send(f"7E8{len(payload)//2:02X}{payload}")
            return self.send("NO DATA")
        if data[0] == 0x09 and data[1] == 0x02:
            return self.send(*vin_frames("VF1TESTVAN1234567", OPTS.no_multiframe))
        return self.send("NO DATA")

class Server(socketserver.ThreadingTCPServer):
    allow_reuse_address = True
    daemon_threads = True

def parse_args():
    ap = argparse.ArgumentParser(description="A fake ELM327 that can also be a bad one.")
    ap.add_argument("--port", type=int, default=35000)
    ap.add_argument("--banner", default="ELM327 v1.5")
    ap.add_argument("--slow-ms", type=int, default=0, help="delay every reply by this many ms")
    ap.add_argument("--drop", type=float, default=0.0, help="fraction of requests to leave unanswered")
    ap.add_argument("--no-multiframe", action="store_true",
                    help="cut every reply off after the first frame, like a clone without flow control")
    ap.add_argument("--no-targeted", action="store_true",
                    help="refuse the receive filter, so one ECU cannot be addressed on its own")
    return ap.parse_args()


if __name__ == "__main__":
    OPTS = parse_args()
    with Server(("127.0.0.1", OPTS.port), Handler) as s:
        print(f"fake ELM327 on 127.0.0.1:{OPTS.port}", flush=True)
        s.serve_forever()
