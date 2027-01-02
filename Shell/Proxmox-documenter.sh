#!/bin/bash

# Proxmox Configuration Documenter
# This script generates documentation for VMs and containers on a Proxmox host


HOST_SHORTNAME=$(hostname -s)
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SERVICES_FILE="${SCRIPT_DIR}/services.txt"
TABLE_STYLE='display: table; width: 100%; max-width: 94ch; table-layout: fixed; box-sizing: border-box; border-collapse: collapse;'


#if the host is pve-mini use this value

    OUTPUT_FILE="/data/code/Documents/proxmox-${HOST_SHORTNAME}.md"
    
    #Make sure the /data/code/Documents directory exists
    if [ -d "/data/code/Documents" ]; then
        OUTPUT_FILE="/data/code/Documents/proxmox-${HOST_SHORTNAME}.md"
    else
        #mount -a if not mounted
        # mount -a
        #check again if /data/code/Documents exists
        if [ ! -d "/data/code/Documents" ]; then
            echo "Error: /data/code/Documents directory does not exist. Please ensure the filesystem is mounted."
            exit 1
        fi
    fi

BOOKMARKS_OUTPUT_FILE="$(dirname "$OUTPUT_FILE")/bookmarks.yaml"
BOOKMARKS_TEMP_FILE=$(mktemp "$(dirname "$BOOKMARKS_OUTPUT_FILE")/.bookmarks.yaml.XXXXXX") || {
    echo "Error: could not create temporary bookmarks file in $(dirname "$BOOKMARKS_OUTPUT_FILE")" >&2
    exit 1
}
BOOKMARKS_GENERATION_FAILED=0
trap 'rm -f "${BOOKMARKS_TEMP_FILE:-}" "${BOOKMARKS_FINAL_TEMP_FILE:-}"' EXIT

# Function to decode URL-encoded strings
decode_url() {
    echo "$1" | sed 's/%0A/\n/g; s/%3A/:/g; s/%22/"/g; s/%27/'\''/g; s/%20/ /g; s/%3D/=/g; s/%26/&/g; s/%3F/?/g; s/%2B/+/g; s/%2C/,/g; s/%3B/;/g; s/%28/(/g; s/%29/)/g; s/%5B/[/g; s/%5D/]/g; s/%7B/{/g; s/%7D/}/g; s/%3C/</g; s/%3E/>/g; s/%23/#/g; s/%24/$/g; s/%25/%/g; s/%40/@/g; s/%5E/^/g; s/%60/`/g; s/%7C/|/g; s/%7E/~/g'
}

# Function to look up the default port for a service name in services.txt
get_service_port() {
    local service=$1
    local name port

    if [[ -z "$service" || ! -f "$SERVICES_FILE" ]]; then
        return 1
    fi

    while IFS=':' read -r name port || [[ -n "$name" ]]; do
        name=$(echo "$name" | tr -d '\r' | sed 's/^[[:space:]]*//; s/[[:space:]]*$//')
        port=$(echo "$port" | tr -d '\r' | sed 's/^[[:space:]]*//; s/[[:space:]]*$//')

        # Skip blank lines and comments
        if [[ -z "$name" || "$name" == \#* || -z "$port" ]]; then
            continue
        fi

        if [[ "${name,,}" == "${service,,}" ]]; then
            echo "$port"
            return 0
        fi
    done < "$SERVICES_FILE"

    return 1
}

append_service_bookmark() {
    local service=$1
    local endpoint=$2
    local port abbr scheme

    if [[ ! "$service" =~ ^[A-Za-z0-9.-]+$ ]]; then
        echo "Error: invalid service hostname for bookmarks: $service" >&2
        return 1
    fi
    if [[ ! "$endpoint" =~ ^([0-9]{1,5})(/[A-Za-z0-9._~/-]*)?$ ]] ||
        (( 10#${BASH_REMATCH[1]} < 1 || 10#${BASH_REMATCH[1]} > 65535 )); then
        echo "Error: invalid service endpoint for $service in $SERVICES_FILE: $endpoint" >&2
        return 1
    fi

    port=${BASH_REMATCH[1]}
    abbr=${service:0:2}
    abbr=${abbr^^}
    scheme=http
    [[ "$port" == "443" ]] && scheme=https
    printf '    - "%s":\n        - abbr: "%s"\n          href: "%s://%s:%s"\n' \
        "$service" "$abbr" "$scheme" "$service" "$endpoint"
}

# Function to escape plain text for HTML table cells
escape_html() {
    local text=$1
    text=${text//&/\&amp;}
    text=${text//</\&lt;}
    text=${text//>/\&gt;}
    printf '%s' "$text"
}

# Function to render a fixed 70-column-wide HTML Configuration table from stdin
print_config_table() {
    echo "<table style=\"${TABLE_STYLE}\">"
    echo '<colgroup><col style="width: 32%;"><col style="width: 68%;"></colgroup>'
    echo '<thead>'
    echo '<tr><th style="text-align: left;">Setting</th><th style="text-align: left;">Value</th></tr>'
    echo '</thead>'
    echo '<tbody>'
    while IFS=':' read -r key value; do
        key=$(echo "$key" | sed 's/[[:space:]]*$//')
        value=$(echo "$value" | sed 's/^[[:space:]]*//')
        if [[ -z "$key" && -z "$value" ]]; then
            continue
        fi
        if [[ "$key" == "description" ]]; then
            value=$(decode_url "$value")
            value=$(printf '%s' "$value" | tr -d '\r' | sed '/^[[:space:]]*$/d')
        fi
        if [[ "$key" == "onboot" ]]; then
            key="Start on boot"
            if [[ "$value" == "1" ]]; then
                value="yes"
            else
                value="no"
            fi
        fi
        if [[ "$key" == "description" && "$value" == *"<"*">"* ]]; then
            value=$(printf '%s\n' "${value//$'\n'/ }" | sed -e 's/>[[:space:]]\+</> </g' -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//')
        else
            value=$(escape_html "$value")
            value=${value//$'\n'/<br>}
        fi
        key=$(escape_html "$key")
        printf '<tr><td style="overflow-wrap: anywhere; vertical-align: top;"><strong>%s</strong></td><td style="overflow-wrap: anywhere; word-break: break-word; vertical-align: top;">%s</td></tr>\n' "$key" "$value"
    done
    echo '</tbody>'
    echo '</table>'
}

# Function to list bind mounts and their properties from VM or CT config on stdin
print_bind_mounts() {
    local mode=$1
    local rows=""
    local key value source target fstype opts prop prop_key prop_val props_list opt_token

    while IFS=':' read -r key value; do
        key=$(echo "$key" | sed 's/^[[:space:]]*//; s/[[:space:]]*$//')
        value=$(echo "$value" | sed 's/^[[:space:]]*//; s/[[:space:]]*$//')

        if [[ "$mode" == "ct" ]]; then
            # Proxmox bind mount points: mpN: /host/path,mp=/container/path[,opt=val...]
            if [[ "$key" =~ ^mp[0-9]+$ ]]; then
                IFS=',' read -r -a parts <<< "$value"
                source=$(echo "${parts[0]}" | sed 's/^[[:space:]]*//; s/[[:space:]]*$//')
                # Skip volume-backed mounts (only document host path bind mounts)
                if [[ "$source" != /* ]]; then
                    continue
                fi
                target=""
                props_list=""
                for ((i = 1; i < ${#parts[@]}; i++)); do
                    opt_token=$(echo "${parts[$i]}" | sed 's/^[[:space:]]*//; s/[[:space:]]*$//')
                    [[ -z "$opt_token" ]] && continue
                    if [[ "$opt_token" == *=* ]]; then
                        prop_key=${opt_token%%=*}
                        prop_val=${opt_token#*=}
                        if [[ "$prop_key" == "mp" ]]; then
                            target="$prop_val"
                        else
                            props_list="${props_list:+${props_list}, }${prop_key}=${prop_val}"
                        fi
                    else
                        props_list="${props_list:+${props_list}, }${opt_token}"
                    fi
                done
                [[ -z "$props_list" ]] && props_list="none"
                rows+="<tr><td style=\"overflow-wrap: anywhere; vertical-align: top;\"><strong>$(escape_html "$key")</strong></td><td style=\"overflow-wrap: anywhere; vertical-align: top;\">Bind Mount</td><td style=\"overflow-wrap: anywhere; vertical-align: top;\">$(escape_html "$source")</td><td style=\"overflow-wrap: anywhere; vertical-align: top;\">$(escape_html "$target")</td><td style=\"overflow-wrap: anywhere; vertical-align: top;\">$(escape_html "$props_list")</td></tr>"$'\n'
            # Raw LXC bind mount entries: lxc.mount.entry: <src> <dst> <fstype> <opts>
            elif [[ "$key" == "lxc.mount.entry" ]]; then
                read -r source target fstype opts _ <<< "$value"
                if [[ "$opts" =~ (^|,)r?bind(,|$) ]]; then
                    props_list="fstype=${fstype}, ${opts}"
                    rows+="<tr><td style=\"overflow-wrap: anywhere; vertical-align: top;\"><strong>$(escape_html "$key")</strong></td><td style=\"overflow-wrap: anywhere; vertical-align: top;\">LXC Bind Entry</td><td style=\"overflow-wrap: anywhere; vertical-align: top;\">$(escape_html "$source")</td><td style=\"overflow-wrap: anywhere; vertical-align: top;\">$(escape_html "$target")</td><td style=\"overflow-wrap: anywhere; vertical-align: top;\">$(escape_html "$props_list")</td></tr>"$'\n'
                fi
            fi
        elif [[ "$mode" == "vm" ]]; then
            # VM VirtioFS directory shares: virtiofsN: <dirid>[,opt=val...]
            if [[ "$key" =~ ^virtiofs[0-9]+$ ]]; then
                IFS=',' read -r -a parts <<< "$value"
                source=$(echo "${parts[0]}" | sed 's/^[[:space:]]*//; s/[[:space:]]*$//')
                target="$source"
                props_list=""
                for ((i = 1; i < ${#parts[@]}; i++)); do
                    opt_token=$(echo "${parts[$i]}" | sed 's/^[[:space:]]*//; s/[[:space:]]*$//')
                    [[ -z "$opt_token" ]] && continue
                    props_list="${props_list:+${props_list}, }${opt_token}"
                done
                [[ -z "$props_list" ]] && props_list="none"
                rows+="<tr><td style=\"overflow-wrap: anywhere; vertical-align: top;\"><strong>$(escape_html "$key")</strong></td><td style=\"overflow-wrap: anywhere; vertical-align: top;\">VirtioFS Share</td><td style=\"overflow-wrap: anywhere; vertical-align: top;\">$(escape_html "$source")</td><td style=\"overflow-wrap: anywhere; vertical-align: top;\">$(escape_html "$target")</td><td style=\"overflow-wrap: anywhere; vertical-align: top;\">$(escape_html "$props_list")</td></tr>"$'\n'
            fi
        fi
    done

    if [[ -n "$rows" ]]; then
        echo "### Bind Mounts:"
        echo "<table style=\"${TABLE_STYLE}\">"
        echo '<colgroup><col style="width: 17%;"><col style="width: 16%;"><col style="width: 21%;"><col style="width: 21%;"><col style="width: 25%;"></colgroup>'
        echo '<thead>'
        echo '<tr><th style="text-align: left;">Mount</th><th style="text-align: left;">Type</th><th style="text-align: left;">Source</th><th style="text-align: left;">Target</th><th style="text-align: left;">Properties</th></tr>'
        echo '</thead>'
        echo '<tbody>'
        printf '%s' "$rows"
        echo '</tbody>'
        echo '</table>'
        echo ""
    fi
}

# Function to get VM details
get_vm_details() {
    local vmid=$1
    local status
    local vm_config
    local ip_addresses
    local startup
    status=$(qm status "$vmid" | tr -d '\n')
    vm_config=$(qm config "$vmid")
    startup=$(printf '%s\n' "$vm_config" | awk -F': *' '/^startup:/ {print $2; exit}' | tr -d '\r[:space:]')
    
    echo "## VM ID: $vmid"
    echo ""
    echo "### Status:"
    printf ' `%s`\n' "$status"
    echo ""
    echo "### Configuration:"
    printf '%s\n' "$vm_config" | print_config_table
    echo ""
    printf '%s\n' "$vm_config" | print_bind_mounts vm
    echo "### Startup:"
    echo "<table style=\"${TABLE_STYLE}\">"
    echo '<colgroup><col style="width: 32%;"><col style="width: 68%;"></colgroup>'
    echo '<thead>'
    echo '<tr><th style="text-align: left;">Setting</th><th style="text-align: left;">Value</th></tr>'
    echo '</thead>'
    echo '<tbody>'
    printf '<tr><td style="overflow-wrap: anywhere;">Startup</td><td style="overflow-wrap: anywhere;">%s</td></tr>\n' "$(escape_html "$startup")"
    echo '</tbody>'
    echo '</table>'
    echo ""
    echo "### IP Addresses:"
    if [[ "$status" == *running* ]]; then
        ip_addresses=$(qm guest exec "$vmid" "ip addr show" 2>/dev/null | grep "inet " | grep -v "127.0.0.1" | awk '{print "- `" $2 "`"}')
        if [[ -n "$ip_addresses" ]]; then
            printf '%s\n' "$ip_addresses"
        else
            echo "- Unable to retrieve IP addresses (guest agent may not be installed)"
        fi
    else
        echo "- VM not running"
    fi
    echo ""
}

# Function to get Container details
get_ct_details() {
    local ctid=$1
    local status
    local ct_config
    local hostname
    local service_port
    local ip_addresses
    status=$(pct status "$ctid" | tr -d '\n')
    ct_config=$(pct config "$ctid")
    hostname=$(printf '%s\n' "$ct_config" | awk -F': *' '/^hostname:/ {print $2; exit}' | tr -d '\r[:space:]')
    
    echo "## Container ID: $ctid"
    echo ""
    echo "### Status:"
    printf '`%s`\n' "$status"
    echo ""
    if service_port=$(get_service_port "$hostname"); then
        echo "### Service URL:"
        echo "http://${hostname}:${service_port}"
        echo ""
        if ! append_service_bookmark "$hostname" "$service_port" >> "$BOOKMARKS_TEMP_FILE"; then
            BOOKMARKS_GENERATION_FAILED=1
        fi
    fi
    echo "### Configuration:"
    printf '%s\n' "$ct_config" | print_config_table
    echo ""
    printf '%s\n' "$ct_config" | print_bind_mounts ct
    echo "### Resources:"
    memory=$(pct config $ctid | grep "^memory" | awk '{print $2}')
    swap=$(pct config $ctid | grep "^swap" | awk '{print $2}')
    rootfs=$(pct config $ctid | grep "^rootfs" | awk -F',' '{print $1}' | cut -d' ' -f2)
    rootfssize=$(pct config $ctid | grep "^rootfs" | awk -F',' '{print $2}' | cut -d' ' -f2)
    diskfree=$(pct df $ctid | grep "rootfs" | awk '{print $6}')
    startup=$(pct config $ctid | grep "^startup" | awk '{print $2}')
    privileged=$(pct config $ctid | grep "^unprivileged" | awk '{print $2}')
    uptime=$(pct exec $ctid uptime 2>/dev/null | awk -F': ' '{print $1}' | cut -d',' -f1)
    if [[ "$privileged" == "1" ]]; then
        privileged_mode="Unprivileged"
    else
        privileged_mode="Privileged"
    fi
    echo "<table style=\"${TABLE_STYLE}\">"
    echo '<colgroup><col style="width: 32%;"><col style="width: 68%;"></colgroup>'
    echo '<thead>'
    echo '<tr><th style="text-align: left;">Resource</th><th style="text-align: left;">Value</th></tr>'
    echo '</thead>'
    echo '<tbody>'
    printf '<tr><td style="overflow-wrap: anywhere;">Memory</td><td style="overflow-wrap: anywhere;">%sMB</td></tr>\n' "$(escape_html "$memory")"
    printf '<tr><td style="overflow-wrap: anywhere;">Swap</td><td style="overflow-wrap: anywhere;">%sMB</td></tr>\n' "$(escape_html "$swap")"
    printf '<tr><td style="overflow-wrap: anywhere;">Disk (rootfs)</td><td style="overflow-wrap: anywhere;">%s</td></tr>\n' "$(escape_html "$rootfs")"
    printf '<tr><td style="overflow-wrap: anywhere;">Disk Size (rootfs)</td><td style="overflow-wrap: anywhere;">%s</td></tr>\n' "$(escape_html "$rootfssize")"
    printf '<tr><td style="overflow-wrap: anywhere;">Disk Free percentage (rootfs)</td><td style="overflow-wrap: anywhere;">%s percent</td></tr>\n' "$(escape_html "$diskfree")"
    printf '<tr><td style="overflow-wrap: anywhere;">Startup</td><td style="overflow-wrap: anywhere;">%s</td></tr>\n' "$(escape_html "$startup")"
    printf '<tr><td style="overflow-wrap: anywhere;">Privilege Mode</td><td style="overflow-wrap: anywhere;">%s</td></tr>\n' "$(escape_html "$privileged_mode")"
    printf '<tr><td style="overflow-wrap: anywhere;">Uptime</td><td style="overflow-wrap: anywhere;">%s</td></tr>\n' "$(escape_html "$uptime")"
    echo '</tbody>'
    echo '</table>'
    echo ""
    echo "### IP Addresses:"
    if [[ "$status" == *running* ]]; then
        ip_addresses=$(pct exec "$ctid" ip addr show 2>/dev/null | grep "inet " | grep -v "127.0.0.1" | awk '{print "- `" $2 "`"}')
        if [[ -n "$ip_addresses" ]]; then
            printf '%s\n' "$ip_addresses"
        else
            echo "- Unable to retrieve IP addresses"
        fi
    else
        echo "- Container not running"
    fi
    echo ""
}

# Start documentation
{
    echo "# Proxmox Configuration Documentation"
    echo "> Generated on $(date)"
    echo ""
    
    echo "## Virtual Machines"
    echo ""
    
    # Get list of VMs
    qm list | tail -n +2 | while read -r line; do
        vmid=$(echo $line | awk '{print $1}')
        if [[ -n "$vmid" && "$vmid" != "VMID" ]]; then
            get_vm_details $vmid
        fi
    done
    
    echo "## Containers"
    echo ""
    
    
    # Get list of containers
    while IFS= read -r ctid; do
        if [[ -n "$ctid" && "$ctid" != "VMID" ]]; then
            get_ct_details "$ctid"
        fi
    done < <(pct list | tail -n +2 | awk '{print $1}')
    
    echo "## Host Disk Space Summary"
    echo ""
    echo "<table style=\"${TABLE_STYLE}\">"
    echo '<colgroup><col style="width: 22%;"><col style="width: 8%;"><col style="width: 8%;"><col style="width: 10%;"><col style="width: 6%;"><col style="width: 46%;"></colgroup>'
    echo '<thead>'
    echo '<tr><th style="text-align: left;">Filesystem</th><th style="text-align: right;">Size</th><th style="text-align: right;">Used</th><th style="text-align: right;">Available</th><th style="text-align: right;">Use</th><th style="text-align: left;">Mounted on</th></tr>'
    echo '</thead>'
    echo '<tbody>'
    df -h | tail -n +2 | while read -r filesystem size used available percent mountpoint; do
        printf '<tr><td style="overflow-wrap: anywhere;">%s</td><td style="text-align: right; overflow-wrap: anywhere;">%s</td><td style="text-align: right; overflow-wrap: anywhere;">%s</td><td style="text-align: right; overflow-wrap: anywhere;">%s</td><td style="text-align: right; overflow-wrap: anywhere;">%s</td><td style="overflow-wrap: anywhere;">%s</td></tr>\n' \
            "$(escape_html "$filesystem")" "$(escape_html "$size")" "$(escape_html "$used")" \
            "$(escape_html "$available")" "$(escape_html "$percent")" "$(escape_html "$mountpoint")"
    done
    echo '</tbody>'
    echo '</table>'
    echo ""
    
} > "$OUTPUT_FILE"

chmod 666 "$OUTPUT_FILE"
echo "Documentation generated in $OUTPUT_FILE"

if [[ "$BOOKMARKS_GENERATION_FAILED" -ne 0 ]]; then
    echo "Error: failed to collect container bookmarks" >&2
    exit 1
fi

BOOKMARKS_FINAL_TEMP_FILE=$(mktemp "$(dirname "$BOOKMARKS_OUTPUT_FILE")/.bookmarks.yaml.XXXXXX") || {
    echo "Error: could not create temporary bookmarks file in $(dirname "$BOOKMARKS_OUTPUT_FILE")" >&2
    exit 1
}

if [[ -s "$BOOKMARKS_TEMP_FILE" ]]; then
    {
        printf -- '- Services:\n'
        cat "$BOOKMARKS_TEMP_FILE"
    } > "$BOOKMARKS_FINAL_TEMP_FILE" || {
        echo "Error: failed to assemble bookmarks file at $BOOKMARKS_OUTPUT_FILE" >&2
        exit 1
    }
else
    printf -- '- Services: []\n' > "$BOOKMARKS_FINAL_TEMP_FILE" || {
        echo "Error: failed to assemble bookmarks file at $BOOKMARKS_OUTPUT_FILE" >&2
        exit 1
    }
fi

if ! chmod 644 "$BOOKMARKS_FINAL_TEMP_FILE" ||
    ! mv -f "$BOOKMARKS_FINAL_TEMP_FILE" "$BOOKMARKS_OUTPUT_FILE"; then
    echo "Error: failed to write bookmarks file at $BOOKMARKS_OUTPUT_FILE" >&2
    exit 1
fi

echo "Bookmarks generated in $BOOKMARKS_OUTPUT_FILE"
