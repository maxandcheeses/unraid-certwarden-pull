#### Cert Warden Pull

Installs this server's webGUI certificate from Cert Warden. It pulls the certificate over HTTPS, using one API key for the certificate and one for the private key. It installs the certificate only when it changed, and rolls nginx back if the reload fails. Configure everything under Settings → User Utilities → Cert Warden Pull.

**Maintainer:** Maxwell Luong

**GitHub:** https://github.com/maxandcheeses/unraid-certwarden-pull
