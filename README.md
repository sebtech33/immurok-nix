# immurok-nixos

Declarative NixOS module for **[immurok](https://github.com/immurok/app-linux-rs)** (`v0.9.4`), providing the BLE fingerprint authentication daemon, CLI/TUI (imk, immurok-cli and immurok-cli tui), optional GUI integration (official gui application), PAM rules, and declarative feature toggle enforcement.

> **Hardware Note:** `immurok` communicates over Bluetooth Low Energy (BLE). USB connection is for charging only.

---

## Repository Structure

```text
.
├── flake.nix
└── modules/
    └── immurok.nix
```

This flake only exports NixOS modules (`nixosModules.default` and `nixosModules.immurok`) so it can be imported into an existing NixOS configuration or flake. It does not define a standalone NixOS system.

---

## Usage

> ![NOTE]
> The [Wiki](https://github.com/sebtech33/immurok-nix/wiki) is enabled and would recommend you to go there and look if you need help setting it up or need more references.

### 1. Import via Flake (Recommended)

Add this repository to your NixOS flake inputs and include `immurok.nixosModules.default` in your system modules:

```nix
{
  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";
    immurok.url = "github:sebtech33/immurok-nix";
  };

  outputs = { nixpkgs, immurok, ... }: {
    nixosConfigurations.<your-hostname> = nixpkgs.lib.nixosSystem {
      system = "x86_64-linux";
      modules = [
        immurok.nixosModules.default
        ./configuration.nix
      ];
    };
  };
}
```

### 2. Local File Import (Non-Flake `configuration.nix`)

You can also copy `modules/immurok.nix` directly into your NixOS configuration directory and import it locally:

```nix
{
  imports = [ ./immurok.nix ];

  services.immurok = {
    enable = true;
  };
}
```

---

## Example `configuration.nix`

```nix
{
  services.immurok = {
    enable = true;
    gui = true;

    features = {
      sudo = true;
      polkit = true;
      unlockScreen = true;
      longPressToLock = true;
      sshAgentTakeover = null;
    };

    pam = {
      enable = true;
      sudo = true;
      polkit = true;
    };

    extras = {
      exposeHelpers = false;
      daemonArgs = [ ];
      daemonEnvironment = {
        RUST_LOG = "info";
      };
    };
  };
}
```

---

## Module Options Reference

All options live under `services.immurok`.

### Core Options

| Option | Type | Default | Description |
| :--- | :--- | :--- | :--- |
| `services.immurok.enable` | `bool` | `false` | Enables the `immurok` module, installs CLI/TUI tools, sets up the isolated `immurok` system user and state/log/runtime directories, and runs `immurok-daemon`. Sets `hardware.bluetooth.enable = lib.mkDefault true` (BLE is required; USB is charging-only) and `security.polkit.enable = lib.mkDefault true`. |
| `services.immurok.gui` | `bool` | `true` | Enables GUI integration: desktop entry, icons, D-Bus activation service (`com.immurok.Settings.service`), and the `immurok-agent` systemd user service (`immurok-session-agent`). Set to `false` for headless or CLI/TUI-only setups. |

### Feature Toggles (`services.immurok.features.*`)

Each feature option maps to a key in `/var/lib/immurok/settings.json` and accepts:
* `null` (default): **App-managed.** NixOS does not overwrite this key, allowing you to toggle it freely in the GUI/app.
* `true`: **Enforced enabled.** Applied before `immurok-daemon` starts.
* `false`: **Enforced disabled.** Applied before `immurok-daemon` starts.

| Option | Type | Default | `settings.json` Key | Description |
| :--- | :--- | :--- | :--- | :--- |
| `services.immurok.features.sudo` | `nullOr bool` | `null` | `unlock_sudo` | Enables or disables fingerprint authentication for `sudo`. |
| `services.immurok.features.polkit` | `nullOr bool` | `null` | `unlock_polkit` | Enables or disables fingerprint authentication for Polkit system authorization. |
| `services.immurok.features.unlockScreen` | `nullOr bool` | `null` | `unlock_screen` | Enables or disables screen unlock via `immurok`. |
| `services.immurok.features.longPressToLock` | `nullOr bool` | `null` | `lock_screen` | Enables or disables long-press on the device to lock the session. |
| `services.immurok.features.sshAgentTakeover` | `nullOr bool` | `null` | `ssh_takeover` | Enables or disables SSH agent takeover. |

### PAM Options (`services.immurok.pam.*`)

| Option | Type | Default | Description |
| :--- | :--- | :--- | :--- |
| `services.immurok.pam.enable` | `bool` | `true` | Enables PAM integration using `pam_immurok.so`. |
| `services.immurok.pam.sudo` | `bool` | `true` | Installs the `pam_immurok.so` authentication rule on the `sudo` PAM service. |
| `services.immurok.pam.polkit` | `bool` | `true` | Installs the `pam_immurok.so` authentication rule on `polkit-1` when Polkit is enabled. |

> **Polkit Note:** Disabling `security.polkit.enable` disables Polkit authorization and session lock/unlock support. Assertions prevent enabling Polkit PAM or forcing `features.polkit = true` while `security.polkit.enable` is `false`.

### Low-Level & Helper Options (`services.immurok.extras.*`)

| Option | Type | Default | Description |
| :--- | :--- | :--- | :--- |
| `services.immurok.extras.exposeHelpers` | `bool` | `false` | Exposes internal helper scripts (`ble-notify-helper.py`, `immurok-auth-dialog`, `immurok-pam-helper`) in the system `PATH`. Kept hidden by default. |
| `services.immurok.extras.daemonArgs` | `listOf str` | `[ ]` | Extra command-line arguments passed to `immurok-daemon` via `IMMUROK_DAEMON_ARGS`. |
| `services.immurok.extras.daemonEnvironment` | `attrsOf str` | `{ }` | Extra environment variables set on the `immurok-daemon` systemd service. |

---

## Verification

1. **Daemon status:**
   ```bash
   systemctl status immurok-daemon.service
   ```
2. **Enforced settings file:**
   ```bash
   sudo cat /var/lib/immurok/settings.json
   ```
3. **User session agent (when `gui = true`):**
   ```bash
   systemctl --user status immurok-agent.service
   ```

---

# License
I do not have much experience with licenses so I chose to keep it the same as what the [original repo](https://github.com/immurok/app-linux-rs). If this is a problem or is wrong please tell me.

---

# Background
I made this with some help from AI, because the device does not officially have support for NixOS and I found this out after having pledged for the device on [Kickstarter](https://www.kickstarter.com/projects/immurok/immurokwireless-fingerprint-auth-key-for-mac-and-linux). I also don't have so much experiance with creating flakes or any "big" projects so if you use this please bear with me as I learn. Ill try to be as much helpful as I can.

---

# AI
This was made with the help from AI. I didnt use an agent that did everything, I used it to learn and understand what to do. It may be inefficient or wrong in every way, I dont know. It works and thats the first step. If someone wants to add to it or make it better with me, fork it or make a better alternative, go ahead. This was a fun project to do (even with AI, and sorry for that)!
