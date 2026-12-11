import { Controller } from "@hotwired/stimulus";

// Form behavior for the Static Site Sync settings:
//   - hide the credentials block when ZIP is selected
//   - swap the action: Download button for ZIP, floating Save bar for network protocols
//   - for Roe Hosting: show only Site URL + Site Token (hide port, username, SSH key, remote path)
//   - for SFTP/FTPS: snap default port (22/21) and toggle SSH key vs password
export default class extends Controller {
  static targets = [
    "credentials", "protocolGroup", "zipAction", "saveBar", "port",
    "passwordAuth", "keyAuth", "ftpOnly", "hostLabel", "hostInput", "passwordLabel"
  ];

  protocolChanged(event) {
    const value = event.target.value;
    const isZip = value === "zip";
    const isFtps = value === "ftps";
    const isSftp = value === "sftp";
    const isRoeHosting = value === "roe_hosting";

    if (this.hasCredentialsTarget) {
      this.credentialsTarget.classList.toggle("hidden", isZip);
    }

    if (this.hasZipActionTarget) this.zipActionTarget.classList.toggle("hidden", !isZip);
    if (this.hasSaveBarTarget) this.saveBarTarget.classList.toggle("hidden", isZip);

    if (isZip) return;

    this.ftpOnlyTargets.forEach((el) => {
      el.classList.toggle("hidden", isRoeHosting);
    });

    if (this.hasHostLabelTarget) {
      this.hostLabelTarget.textContent = isRoeHosting ? "Site URL" : "Host";
    }
    if (this.hasHostInputTarget) {
      this.hostInputTarget.placeholder = isRoeHosting
        ? "https://your-site.go-roe.net"
        : "ftp.yourhost.com";
    }
    if (this.hasPasswordLabelTarget) {
      this.passwordLabelTarget.textContent = isRoeHosting ? "Site Token" : "Password";
    }

    if (this.hasPortTarget && !isRoeHosting) {
      const defaults = { sftp: "22", ftps: "21" };
      const current = this.portTarget.value.trim();
      if (current === "" || current === "22" || current === "21") {
        this.portTarget.value = defaults[value] || current;
      }
    }

    if (this.hasPasswordAuthTarget) {
      this.passwordAuthTarget.classList.toggle("hidden", !(isFtps || isRoeHosting));
    }
    if (this.hasKeyAuthTarget) {
      this.keyAuthTarget.classList.toggle("hidden", !isSftp);
    }
  }
}
