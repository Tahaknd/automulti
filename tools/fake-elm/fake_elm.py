"""A minimal ELM327 over TCP, enough to exercise readiness and the ported PIDs.

Answers headers-on, spaces-off, like the app configures a real adapter. Only one ECU (7E8).
Deliberately small and separate from the reference engine's simulator so nothing there is touched.
"""
import socketserver, threading, time, random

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

class Handler(socketserver.StreamRequestHandler):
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

    def send(self, text):
        self.request.sendall((text + "\r\r>").encode())

    def reply(self, cmd):
        if not cmd:
            return
        if cmd.startswith("AT"):
            if cmd == "ATZ":    return self.send("ELM327 v1.5")
            if cmd == "ATRV":   return self.send("13.9V")
            if cmd == "ATDPN":  return self.send("6")
            return self.send("OK")
        try:
            data = bytes.fromhex(cmd)
        except ValueError:
            return self.send("?")
        if not data:
            return self.send("?")
        if data[0] == 0x01:
            pid = data[1]
            if pid % 0x20 == 0:
                return self.send(f"7E806 41{pid:02X}{bitmap(pid)}")
            if pid in SUPPORTED and (v := value(pid)) is not None:
                payload = f"41{pid:02X}{v}"
                return self.send(f"7E8{len(payload)//2:02X}{payload}")
            return self.send("NO DATA")
        if data[0] == 0x09 and data[1] == 0x02:
            vin = "VF1DEMOVIN000001".encode().hex().upper()
            return self.send(f"7E81014490201{vin}")
        return self.send("NO DATA")

class Server(socketserver.ThreadingTCPServer):
    allow_reuse_address = True
    daemon_threads = True

if __name__ == "__main__":
    with Server(("127.0.0.1", 35000), Handler) as s:
        print("fake ELM327 on 127.0.0.1:35000", flush=True)
        s.serve_forever()
