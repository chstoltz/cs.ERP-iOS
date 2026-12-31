#ifndef CS_CNET_H
#define CS_CNET_H
#include <stddef.h>
#include <stdint.h>

// Netzzugriffe der Tools, für die Swift keine tragbare Schnittstelle hat (iOS und Linux). Adressen immer als Text, Zeiten in Millisekunden.

/// Ein Ping: Ziel und Reichweite hinein, Zeit und Absender der Antwort heraus. kind: 0 keine Antwort, 1 Ziel, 2 Station auf dem Weg
struct cnet_echo { char ip[46]; int ttl; double ms; char from[46]; int kind; };
/// Alle Pings eines Aufrufs gehen über dieselbe Adressart. 0 = gesendet, sonst errno
int cnet_echo(struct cnet_echo *e, int n, int gap, int wait);

/// Verbindungsversuch: state 0 keine Antwort, 1 offen, 2 abgelehnt
struct cnet_port { char ip[46]; int port; int state; };
void cnet_ports(struct cnet_port *p, int n, int wait, void *context, void (*step)(void *context, int done));

/// Adresse zu einem Namen (IPv4 zuerst); 0 = gefunden
int cnet_resolve(const char *host, char out[46]);
/// Erster eingestellter DNS-Server; 0 = gefunden
int cnet_dns(char out[46]);
/// Eigene IPv4-Adresse im WLAN oder am Kabel; 0 = gefunden
int cnet_own(uint32_t *ip, int *prefix);

/// Offene Verbindung oder -1 (errno); schreiben und lesen warten höchstens wait
int cnet_tcp(const char *ip, int port, int wait);
int cnet_udp(const char *ip, int port);
int cnet_write(int fd, const uint8_t *data, size_t n, int wait);
/// > 0 gelesen, 0 geschlossen, -1 Zeit abgelaufen oder Fehler
int cnet_read(int fd, uint8_t *data, size_t n, int wait);
void cnet_close(int fd);
#endif
