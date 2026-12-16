# ===========================================================================
# HyprBazzite - Custom bootc image based on Bazzite with Hyprland
# ===========================================================================

# BASE_IMAGE selects which Bazzite variant to build on. CI overrides it per
# build variant (see the matrix in .github/workflows/build.yml):
#   - default -> ghcr.io/ublue-os/bazzite:stable-<fedora>.<date>
#   - nvidia  -> ghcr.io/ublue-os/bazzite-nvidia-open:stable-<fedora>.<date>
# The tag is PINNED (not floating :stable) so Renovate can open PRs bumping the
# date-stamped tag — that's what makes upstream base updates visible/reviewable.
# Declared before the first FROM so it can be referenced in the final FROM.
ARG BASE_IMAGE=ghcr.io/ublue-os/bazzite:stable-45.20261216

# ---------------------------------------------------------------------------
# Stage 1: Download external assets (fonts, themes)
# ---------------------------------------------------------------------------
# Tiny build-only stage: just needs curl + unzip to fetch fonts/themes, which
# are plain data files COPY'd into the final image (no musl/glibc concern).
# Alpine (~7MB) instead of Fedora (~150MB) makes this stage pull faster.
# Renovate manages this tag (tag-only, no digest pin) — see .github/renovate.json5.
FROM alpine:3.25 AS assets

ARG NERD_FONTS_VERSION=v3.5.1

# Install download utilities
RUN apk add --no-cache curl unzip

RUN curl -fsSL --retry 5 --retry-delay 10 --retry-all-errors -o /tmp/jb-mono.zip \
    "https://github.com/ryanoasis/nerd-fonts/releases/download/${NERD_FONTS_VERSION}/JetBrainsMono.zip" && \
    unzip -o /tmp/jb-mono.zip -d /fonts/ && \
    rm -f /tmp/jb-mono.zip

RUN curl -fsSL --retry 5 --retry-delay 10 --retry-all-errors -L \
    https://github.com/dracula/gtk/archive/master.zip -o /tmp/dracula-gtk.zip && \
    unzip -q /tmp/dracula-gtk.zip -d /tmp && \
    mkdir -p /themes/Dracula && mv /tmp/gtk-master/* /themes/Dracula/ && \
    rm -rf /tmp/dracula-gtk.zip /tmp/gtk-master

RUN mkdir -p /qt5ct/colors && \
    curl -fsSL --retry 5 --retry-delay 10 --retry-all-errors -o /qt5ct/colors/Dracula.conf \
    https://raw.githubusercontent.com/dracula/qt5/master/Dracula.conf

# ===========================================================================
# Stage 3: Final Image
# ===========================================================================
# Base is pinned to a date-stamped stable tag (stable-<fedora>.<date>) and bumped
# by Renovate. We pin the TAG, not a digest: a digest pin forces a full ~8GB
# re-pull every build, whereas the date-stamped tag updates cleanly through a
# Renovate PR while staying reproducible for any given commit.
FROM ${BASE_IMAGE}

# Build arguments for versioning
ARG SHA_HEAD_SHORT=unknown
ARG BUILD_STAMP

# ---------------------------------------------------------------------------
# Step 1: Image metadata and build identification
# ---------------------------------------------------------------------------
RUN build_id="${BUILD_STAMP:-stable.$(date -u +%Y%m%d)-${SHA_HEAD_SHORT:-unknown}}" && \
    echo "TBLUE_BUILD_ID=$build_id" >> /usr/lib/os-release && \
    sed -i "s/^PRETTY_NAME=.*/PRETTY_NAME=\"HyprBazzite ($build_id)\"/" /usr/lib/os-release && \
    sed -i 's/^NAME=.*/NAME="HyprBazzite"/' /usr/lib/os-release

# ---------------------------------------------------------------------------
# Step 2: Enable COPR repositories
# ---------------------------------------------------------------------------
RUN --mount=type=cache,dst=/var/cache \
    for repo in lionheartp/Hyprland erikreider/SwayNotificationCenter fed500/wvkbd hhd-dev/hhd atim/starship; do \
      dnf5 -y copr enable "$repo"; \
    done && \
    dnf5 -y clean all

# ---------------------------------------------------------------------------
# Step 3: Remove Plasma desktop packages
# ---------------------------------------------------------------------------
RUN --mount=type=cache,dst=/var/cache \
    dnf5 -y remove --setopt=protected_packages= \
    akonadi-server sddm baloo kate dolphin konsole khelpcenter \
    "plasma-*" "kde*" "gnome-*" "kf5-*" "kf6-*" && \
    dnf5 -y clean all

# ---------------------------------------------------------------------------
# Step 3b: Satisfy hyprland's Xwayland dependency on Terra-based bases
# ---------------------------------------------------------------------------
# Newer Bazzite bases ship terra-xorg-x11-server-Xwayland, which conflicts with
# Fedora's xorg-x11-server-Xwayland and does not advertise the arch-qualified
# "xorg-x11-server-Xwayland(x86-64)" capability that the Hyprland COPR's
# hyprland package requires, so dnf can't resolve it. Xwayland is already
# installed, so declare the capability with an empty shim package instead of
# swapping out Terra's build (--nosignature: the local shim is unsigned).
# No-op when the capability already exists.
RUN --mount=type=cache,dst=/var/cache \
    if ! rpm -q --whatprovides 'xorg-x11-server-Xwayland(x86-64)' >/dev/null 2>&1 && \
       rpm -q terra-xorg-x11-server-Xwayland >/dev/null 2>&1; then \
      dnf5 -y install rpm-build && \
      mkdir -p /tmp/shim && \
      printf '%s\n' \
        'Name: hyprbazzite-xwayland-shim' \
        'Version: 1' \
        'Release: 1' \
        'Summary: Declares the Xwayland capability provided by the Terra build' \
        'License: MIT' \
        'BuildArch: noarch' \
        'Provides: xorg-x11-server-Xwayland(x86-64)' \
        '%description' \
        'Empty shim; see Containerfile.' \
        '%files' > /tmp/shim/shim.spec && \
      rpmbuild -bb --define "_topdir /tmp/shim" /tmp/shim/shim.spec && \
      rpm -i --nosignature /tmp/shim/RPMS/noarch/hyprbazzite-xwayland-shim-1-1.noarch.rpm && \
      dnf5 -y remove rpm-build && \
      rm -rf /tmp/shim; \
    fi && \
    dnf5 -y clean all

# ---------------------------------------------------------------------------
# Step 4: Install HyprBazzite packages
# ---------------------------------------------------------------------------
# No --skip-unavailable: a missing package must fail the build.
# (LACT: use its Flatpak, as upstream recommends on Fedora Atomic.)
# Secrets: Fedora 45 replaces gnome-keyring with oo7 (Secret Service daemon,
# its portal, and the PAM module that unlocks the keyring at login; sddm's own
# PAM file already references pam_oo7). oo7 ships no D-Bus activation file, so
# system_files adds usr/share/dbus-1/services/org.freedesktop.secrets.service.
RUN --mount=type=cache,dst=/var/cache \
    --mount=type=cache,dst=/var/log \
    dnf5 -y install \
    hyprland hyprland-guiutils hyprlock hypridle hyprpicker hyprpaper uwsm hyprland-uwsm \
    awww waybar SwayNotificationCenter wofi wvkbd \
    xdg-desktop-portal-hyprland lxqt-policykit sddm \
    openrgb openrgb-udev-rules \
    zsh starship lsd git chezmoi kitty tmux fastfetch jq ripgrep socat libnotify \
    hhd adjustor hhd-ui \
    rom-properties lutris steam-devices \
    brightnessctl gparted systemd-devel btop \
    nemo nemo-fileroller tumbler gvfs gvfs-mtp gvfs-gphoto2 gvfs-nfs gvfs-fuse gvfs-smb \
    network-manager-applet pavucontrol \
    oo7-daemon oo7-portal pam_oo7 oo7-cli seahorse libsecret libsecret-devel gcr gcr-devel \
    blueman breeze-icon-theme papirus-icon-theme papirus-icon-theme-dark \
    qt5ct qt6ct \
    jetbrains-mono-fonts \
    wl-clipboard grim slurp playerctl imv swappy mpv cliphist \
    ImageMagick fcitx5 ocean-sound-theme && \
    dnf5 -y autoremove && \
    dnf5 -y clean all

# ---------------------------------------------------------------------------
# Step 5: Copy system files and assets into image
# ---------------------------------------------------------------------------
COPY system_files/usr/ /usr/
COPY --from=assets /fonts /usr/share/fonts/
COPY --from=assets /themes/Dracula /usr/share/themes/Dracula
COPY --from=assets /qt5ct/colors /usr/share/qt5ct/colors

# ---------------------------------------------------------------------------
# Step 5a: Map the PPD "performance" profile to hyprbazzite-performance
# ---------------------------------------------------------------------------
# tuned-ppd only reads /etc/tuned/ppd.conf, and /usr/etc is not allowed in a
# bootc image, so patch the base's file in place (the profile itself ships in
# /usr/lib/tuned/profiles). Fails the build if the mapping didn't take.
RUN if [ -f /etc/tuned/ppd.conf ]; then \
        sed -i 's/^performance=.*/performance=hyprbazzite-performance/' /etc/tuned/ppd.conf; \
    else \
        install -d /etc/tuned && \
        printf '%s\n' '[main]' 'default=balanced' 'battery_detection=true' 'sysfs_acpi_monitor=true' '' \
            '[profiles]' 'power-saver=powersave-bazzite' 'balanced=balanced-bazzite' \
            'performance=hyprbazzite-performance' '' '[battery]' \
            'balanced=balanced-battery-bazzite' 'power-saver=powersave-battery-bazzite' > /etc/tuned/ppd.conf; \
    fi && \
    grep -q '^performance=hyprbazzite-performance' /etc/tuned/ppd.conf

# ---------------------------------------------------------------------------
# Step 5b: Image signature policy
# ---------------------------------------------------------------------------
# Bazzite's policy only verifies ghcr.io/ublue-os. With cosign.pub committed
# (see SETUP.md), pulls of this image must be signed by that key.
ARG IMAGE_REF=ghcr.io/tvorfreude/hyprbazzite
RUN --mount=type=bind,target=/ctx \
    if [ -f /ctx/cosign.pub ]; then \
        install -Dm0644 /ctx/cosign.pub /etc/pki/containers/hyprbazzite.pub && \
        mkdir -p /etc/containers/registries.d && \
        printf 'docker:\n  %s:\n    use-sigstore-attachments: true\n' "${IMAGE_REF}" \
            > /etc/containers/registries.d/hyprbazzite.yaml && \
        found=0 && \
        for policy in /etc/containers/policy.json /usr/etc/containers/policy.json; do \
            [ -f "$policy" ] || continue; \
            jq --arg ref "${IMAGE_REF}" \
               '.transports.docker[$ref] = [{"type": "sigstoreSigned", "keyPath": "/etc/pki/containers/hyprbazzite.pub", "signedIdentity": {"type": "matchRepository"}}]' \
               "$policy" > /tmp/policy.json && \
            mv /tmp/policy.json "$policy" && found=1; \
        done && \
        [ "$found" = 1 ] || { echo "ERROR: no containers policy.json to add ${IMAGE_REF} to" >&2; exit 1; }; \
    fi

# ---------------------------------------------------------------------------
# Step 7: Seed new home directories (/etc/skel)
# ---------------------------------------------------------------------------
# Real copies: useradd copies symlinks as-is, and links into /usr are
# read-only. /usr/share/hyprbazzite/config stays for accounts from older
# images that still link into it (hyprbazzite-user-firstboot replaces those).
RUN cp -a /usr/lib/hyprbazzite/skel/. /etc/skel/ && \
    mkdir -p /usr/share/hyprbazzite/config && \
    cp -af /usr/lib/hyprbazzite/skel/.config/. /usr/share/hyprbazzite/config/

# ---------------------------------------------------------------------------
# Step 8: Set permissions on scripts and executables
# ---------------------------------------------------------------------------
RUN chmod +x /usr/bin/wallpaper-cycle /usr/bin/hyprbazzite-session && \
    find /usr/libexec/ -type f -exec chmod +x {} + && \
    chmod +x /usr/lib/tuned/profiles/hyprbazzite-performance/pcie-power.sh

# Bazzite's ujust entry point imports a fixed list of recipe files, so ours
# (the hypr-* recipes) is never loaded unless it is imported explicitly.
RUN grep -q 85-hyprbazzite.just /usr/share/ublue-os/justfile || \
    printf '\nimport? "/usr/share/ublue-os/just/85-hyprbazzite.just"\n' >> /usr/share/ublue-os/justfile

# ---------------------------------------------------------------------------
# Step 9: Configure user defaults, environment, and systemd presets
# ---------------------------------------------------------------------------
RUN usermod -s /bin/zsh root && \
    mkdir -p /etc/default && \
    echo 'SHELL=/bin/zsh' >> /etc/default/useradd && \
    # Set Qt platform theme (gtk3 for consistent theme propagation via GTK settings)
    mkdir -p /usr/lib/environment.d/ && \
    echo 'QT_QPA_PLATFORMTHEME=gtk3' >> /usr/lib/environment.d/10-qtct.conf && \
    echo 'QT_STYLE_OVERRIDE=Fusion' >> /usr/lib/environment.d/10-qtct.conf && \
    # Build font cache
    fc-cache -f && \
    # Set session file permissions
    chmod 0644 /usr/share/wayland-sessions/hyprland.desktop && \
    # Set SDDM theme permissions
    chmod -R 0755 /usr/share/sddm/themes && \
    chmod 0644 /usr/share/sddm/themes/hyprlockish/* && \
    # Enable system services via preset
    units="hhd.service sddm.service tblue-hibernate-setup.service tblue-disable-nonpower-wakeup.service hyprbazzite-flatpak-overrides.service tblue-secureboot-firstboot.service tblue-hhd-enable-user.service hyprbazzite-power-tuning.service hyprbazzite-deep-sleep-setup.service hyprbazzite-console-lid.service" && \
    mkdir -p /usr/lib/systemd/system-preset && \
    printf 'enable %s\n' $units > /usr/lib/systemd/system-preset/50-hyprbazzite.preset && \
    # Apply the preset to our units only. Never `preset-all`: Fedora's
    # `disable *` would turn off what Bazzite enabled (uupd, greenboot...).
    systemctl preset $units && \
    # Enable the per-user first-login service for all users (global user preset
    # + an explicit default.target.wants symlink so it activates without relying
    # on preset timing for freshly-created users)
    mkdir -p /usr/lib/systemd/user-preset && \
    echo "enable hyprbazzite-user-firstboot.service" > /usr/lib/systemd/user-preset/50-hyprbazzite.preset && \
    mkdir -p /usr/lib/systemd/user/default.target.wants && \
    ln -sf ../hyprbazzite-user-firstboot.service \
        /usr/lib/systemd/user/default.target.wants/hyprbazzite-user-firstboot.service && \
    # hypridle, waybar, swaync and awww-daemon run as user units (restart on
    # crash); wanted by the session
    # via graphical-session.target, which hyprbazzite-session.target brings up.
    mkdir -p /usr/lib/systemd/user/graphical-session.target.wants && \
    for u in hypridle waybar swaync awww automation-dnd automation-osk; do \
        ln -sf ../hyprbazzite-$u.service \
            /usr/lib/systemd/user/graphical-session.target.wants/hyprbazzite-$u.service; \
    done && \
    mkdir -p /etc/systemd/user && \
    ln -sf /dev/null /etc/systemd/user/swaync.service && \
    # Same conflict as swaync above: the waybar RPM ships its own generic
    # systemd user unit (XDG-autostart-converted), enabled by default, that
    # runs bare `waybar` with no args - it only ever looks in the default
    # config search paths, never the custom /etc/waybar/config.jsonc +
    # style.css location our own Hyprland-side autostart passes explicitly.
    # Confirmed live on a real machine: it fails immediately ("Missing
    # required resource files"), retries 5x in under a second, then gives
    # up permanently for the rest of the session ("Start request repeated
    # too quickly") - a failed unit for the entire session over something
    # that was never going to work differently on retry.
    ln -sf /dev/null /etc/systemd/user/waybar.service && \
    # Copy dconf theme settings
    mkdir -p /etc/dconf/db/distro.d/ && \
    cp /usr/lib/hyprbazzite/dconf/db/distro.d/00-dracula-theme \
       /usr/lib/hyprbazzite/dconf/db/distro.d/10-sound-theme \
       /etc/dconf/db/distro.d/ && \
    # dconf clients never read these source .d/*.conf files directly - only
    # the compiled binary db at /etc/dconf/db/distro (no .d/ suffix), which
    # only `dconf update` produces. Without this, every setting above was a
    # silent no-op on every install, not just existing ones: there was no
    # compiled db at all for dconf to find. This is a normal /etc file
    # shipped at build time, not runtime-computed state - since nothing
    # ever locally modifies it, ostree's regular /etc 3-way merge already
    # delivers a rebuilt version to existing systems on every upgrade like
    # any other file, with no extra oneshot service needed.
    dconf update

# ---------------------------------------------------------------------------
# Step 10: Cleanup - remove build artifacts from /var
# ---------------------------------------------------------------------------
RUN rm -rf /var/lib/flatpak/* && \
    rm -rf /var/cache/libdnf5/* && \
    rm -rf /var/lib/dnf && \
    rm -rf /var/log/dnf* && \
    rm -rf /var/log/hawkey.log && \
    find /run -mindepth 1 -maxdepth 1 -exec rm -rf {} + 2>/dev/null || true && \
    find /tmp -mindepth 1 -maxdepth 1 -exec rm -rf {} + 2>/dev/null || true && \
    # Validate final image
    bootc container lint
