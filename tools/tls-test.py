#!/usr/bin/env python3
"""Gegenstelle für tools/tls-test.sh: ORDNER PORT DIENST – spricht STARTTLS wie ein Mailserver und danach TLS; nur auf 127.0.0.1."""
import socket, ssl, sys, threading

folder, port, kind = sys.argv[1], int(sys.argv[2]), sys.argv[3] if len(sys.argv) > 3 else ""
ctx = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
ctx.load_cert_chain(folder + "/c", folder + "/k")
TALK = {"smtp": ("220-willkommen\r\n220 bereit", [("EHLO", "250-hallo\r\n250 STARTTLS"), ("STARTTLS", "220 los")]),
        "imap": ("* OK bereit", [("a STARTTLS", "* hinweis\r\na OK los")]), "pop3": ("+OK bereit", [("STLS", "+OK los")])}


def serve(c):
    try:
        if kind:
            hello, talk = TALK[kind]
            c.sendall(hello.encode() + b"\r\n")
            for want, answer in talk:
                if not c.recv(500).decode().startswith(want):
                    return
                c.sendall(answer.encode() + b"\r\n")
        with ctx.wrap_socket(c, server_side=True) as t:
            if t.recv(2000):
                t.sendall(b"HTTP/1.0 200 OK\r\nServer: Probe\r\n\r\n<title>Hallo</title>")
    except OSError:
        pass
    finally:
        c.close()


s = socket.create_server(("127.0.0.1", port))
while True:
    threading.Thread(target=serve, args=(s.accept()[0],), daemon=True).start()
