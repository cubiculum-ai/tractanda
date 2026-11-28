# The signed package must install an incompatible clustered payload without starting it.

coordinated_error() {
    echo "$*" >&2
    exit 1
}

protected_root_file() {
    [ -f "$1" ] && [ ! -L "$1" ] && [ "$(/usr/bin/stat -f %u "$1")" = 0 ] || return 1
    protected_mode=$(/usr/bin/stat -f %Op "$1") || return 1
    [ $((0$protected_mode & 0022)) -eq 0 ]
}

package_value() {
    /usr/bin/plutil -extract "$2" raw -o - "$1"
}

package_hash() {
    /usr/bin/shasum -a 256 "$1" | /usr/bin/awk '{print $1}'
}

require_coordinated_hold() {
    [ -f "$script_dir/coordinated-capability" ] || return 1
    IFS= read -r capability < "$script_dir/coordinated-capability" || coordinated_error 'Missing coordinated capability.'
    IFS= read -r incoming < "$script_dir/manifest-sha256" || coordinated_error 'Missing incoming manifest identity.'
    [ "$capability" = tractanda.document-doctags-code.v1 ] || coordinated_error 'Unknown coordinated capability.'
    registry="$configuration/connections.json"
    instance=default
    if [ -e "$registry" ] || [ -L "$registry" ]; then
        protected_root_file "$registry" || coordinated_error 'The connection registry is not protected.'
        instance=$(package_value "$registry" defaultProfile) || coordinated_error 'Select the managed installation explicitly.'
    fi
    case "$instance" in ''|*[!a-z0-9-]*) coordinated_error 'Invalid managed instance.' ;; esac
    receipt="$installation/receipts/$instance.json"
    [ -e "$receipt" ] || [ -L "$receipt" ] || return 1
    protected_root_file "$receipt" || coordinated_error 'The managed instance receipt is not protected.'
    [ "$(package_value "$receipt" instance)" = "$instance" ] || coordinated_error 'Invalid managed instance receipt.'
    peer_type=$(/usr/bin/plutil -type peerRuntimeConfiguration "$receipt" 2>/dev/null) || return 1
    case "$peer_type" in null) return 1 ;; dictionary) ;; *) coordinated_error 'Invalid managed peer configuration.' ;; esac
    peer_runtime=$(package_value "$receipt" peerRuntimeConfiguration.path) || coordinated_error 'Invalid managed peer configuration.'
    [ -n "$peer_runtime" ] || coordinated_error 'Missing managed peer configuration path.'
    previous_release=$(package_value "$receipt" release) || coordinated_error 'Missing predecessor release.'
    previous_digest=$(package_value "$receipt" manifestSHA256) || coordinated_error 'Missing predecessor manifest identity.'
    case "$previous_release" in "$base/releases/"*) ;; *) coordinated_error 'Invalid predecessor release.' ;; esac
    old_manifest="$previous_release/bundle-manifest.json"
    protected_root_file "$old_manifest" || coordinated_error 'The predecessor manifest is not protected.'
    [ "$(package_hash "$old_manifest")" = "$previous_digest" ] || coordinated_error 'The predecessor manifest differs from its receipt.'
    old_capabilities=$(/usr/bin/plutil -extract canonicalFormats.capabilities xml1 -o - "$old_manifest") || \
        coordinated_error 'The predecessor canonical capability declaration is missing.'
    if printf '%s\n' "$old_capabilities" | /usr/bin/grep -Fq "<string>$capability</string>"; then
        return 1
    fi

    hold_directory="$installation/coordinated-upgrades"
    hold="$hold_directory/$instance.plist"
    [ -d "$hold_directory" ] && [ ! -L "$hold_directory" ] && \
        [ "$(/usr/bin/stat -f '%u:%Lp' "$hold_directory")" = '0:700' ] && protected_root_file "$hold" || \
        coordinated_error 'This clustered upgrade requires a protected coordinated maintenance hold before installation.'
    [ "$(package_value "$hold" profile)" = 'tractanda.macos-coordinated-upgrade.v1' ] && \
        [ "$(package_value "$hold" phase)" = 'quiesced' ] && \
        [ "$(package_value "$hold" instance)" = "$instance" ] && \
        [ "$(package_value "$hold" predecessorReceiptSHA256)" = "$(package_hash "$receipt")" ] && \
        [ "$(package_value "$hold" predecessorManifestSHA256)" = "$previous_digest" ] && \
        [ "$(package_value "$hold" candidateManifestSHA256)" = "$incoming" ] && \
        [ "$(package_value "$receipt" state)" = active ] || coordinated_error 'Coordinated hold does not match this upgrade.'
    store=$(package_value "$receipt" store) || coordinated_error 'Missing predecessor store.'
    [ "$(package_value "$hold" store)" = "$store" ] && \
        [ "$(package_value "$hold" storeID)" = "$(package_value "$store/canonical-reader.json" storeID)" ] || \
        coordinated_error 'Coordinated hold does not match this store.'

    disablement=$(LC_ALL=C /bin/launchctl print-disabled system) || coordinated_error 'Cannot read launchd boot state.'
    for role in server embeddings; do
        label="ai.tractanda.$role.$instance"
        printf '%s\n' "$disablement" | /usr/bin/grep -Fq "\"$label\" => disabled" || \
            coordinated_error "Managed launch service $label is not held disabled."
        if service=$(LC_ALL=C /bin/launchctl print "system/$label" 2>&1); then
            coordinated_error "Managed launch service $label is still loaded."
        fi
        case "$service" in *"Could not find service \"$label\""*) ;; *) coordinated_error "Unable to verify stopped service $label." ;; esac
    done
    return 0
}
