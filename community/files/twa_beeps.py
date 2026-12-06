import math, socket, sys, time

HOST = "192.168.30.50"
PORT = 8004
RATE = 8000
AMP = 110  # 8-bit unsigned: 128 = silence

frames = bytearray()

def tone(freq, dur):
    n = int(RATE * dur)
    for i in range(n):
        v = 128 + int(AMP * math.sin(2 * math.pi * freq * i / RATE))
        frames.append(max(0, min(255, v)))

def silence(dur):
    frames.extend([128] * int(RATE * dur))

# five clear beeps so it is hard to miss
for _ in range(5):
    tone(880, 0.6)
    silence(0.4)

data = bytes(frames)
print("prepared %d bytes (%.1f s)" % (len(data), len(data) / RATE))

s = socket.create_connection((HOST, PORT), timeout=10)
sent = 0
try:
    while sent < len(data):
        chunk = data[sent:sent + 1600]
        s.sendall(chunk)
        sent += len(chunk)
        time.sleep(len(chunk) / RATE)  # pace at playback rate
finally:
    s.close()

print("sent %d bytes" % sent)
