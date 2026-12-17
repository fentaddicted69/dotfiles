bash
#!/usr/bin/env bash
set -euo pipefail

# ==========================================
# Configuration
# ==========================================

SLEEP_AFTER=4
IDLE_THRESHOLD=0.02

AWAKE_FRAMES=(A B C D E)
SLEEP_FRAMES=(G H I J K L M N)

COUNT=0

# ==========================================
# Dependencies
# ==========================================

if ! command -v jq >/dev/null 2>&1; then
    echo "Error: jq is required. Install with: sudo pacman -S jq" >&2
    exit 1
fi

# ==========================================
# CPU utilization
# ==========================================

read_cpu() {
    awk '
        /^cpu / {
            idle = $5 + $6
            total = 0

            # user, nice, system, idle, iowait,
            # irq, softirq, steal
            # Exclude guest and guest_nice (already counted).

            for (i = 2; i <= 9; i++)
                total += $i

            active = total - idle

            printf "%.0f %.0f\n", active, total
            exit
        }
    ' /proc/stat
}

# ==========================================
# NVIDIA RTX 5050 utilization and temperature
# ==========================================

read_gpu() {
    if ! command -v nvidia-smi >/dev/null 2>&1; then
        echo "N/A,N/A"
        return
    fi

    local data

    data=$(nvidia-smi \
        --id=0 \
        --query-gpu=utilization.gpu,temperature.gpu \
        --format=csv,noheader,nounits 2>/dev/null | head -n1) || true

    if [[ -z "$data" ]]; then
        echo "N/A,N/A"
        return
    fi

    echo "$data"
}

# ==========================================
# Intel i5-13450HX CPU package temperature
# ==========================================

read_cpu_temp() {
    local hw name input channel label value

    # Only use Intel coretemp.
    for hw in /sys/class/hwmon/hwmon*; do
        [[ -r "$hw/name" ]] || continue

        name=$(<"$hw/name")

        [[ "$name" == "coretemp" ]] || continue

        # Find the actual CPU package sensor.
        for input in "$hw"/temp*_input; do
            [[ -r "$input" ]] || continue

            channel=${input%_input}
            label="${channel}_label"

            [[ -r "$label" ]] || continue

            label=$(<"$label")

            if [[ "$label" == "Package id 0" ]]; then
                value=$(<"$input")

                if [[ "$value" =~ ^[0-9]+$ ]] && (( value > 0 )); then
                    awk -v t="$value" \
                        'BEGIN { printf "%.0f", t / 1000 }'
                    return
                fi
            fi
        done
    done

    # Never substitute an iGPU or motherboard temperature.
    echo "N/A"
}

# ==========================================
# Waybar JSON output
# ==========================================

emit_frame() {
    local frame="$1"

    jq -cn \
        --arg text "$frame" \
        --arg tooltip "$TOOLTIP" \
        '{
            text: $text,
            tooltip: $tooltip
        }'
}

# ==========================================
# Initial CPU snapshot
# ==========================================

read prev_active prev_total < <(read_cpu)

# ==========================================
# Main loop
# ==========================================

while true; do

    # --------------------------------------
    # CPU utilization
    # --------------------------------------

    read active total < <(read_cpu)

    delta_active=$((active - prev_active))
    delta_total=$((total - prev_total))

    if (( delta_total <= 0 || delta_active < 0 )); then
        CPU_USAGE="0.0000"
    else
        CPU_USAGE=$(awk \
            -v a="$delta_active" \
            -v t="$delta_total" \
            'BEGIN {
                printf "%.4f", a / t
            }')
    fi

    CPU_PCT=$(awk -v u="$CPU_USAGE" 'BEGIN {
        printf "%.0f", u * 100
    }')

    # --------------------------------------
    # NVIDIA GPU utilization and temperature
    # --------------------------------------

    GPU_DATA=$(read_gpu)

    IFS=',' read -r GPU_PCT GPU_TEMP <<< "$GPU_DATA"

    GPU_PCT=${GPU_PCT//[[:space:]]/}
    GPU_TEMP=${GPU_TEMP//[[:space:]]/}

    GPU_PCT=${GPU_PCT:-N/A}
    GPU_TEMP=${GPU_TEMP:-N/A}

    # --------------------------------------
    # Intel CPU package temperature
    # --------------------------------------

    CPU_TEMP=$(read_cpu_temp)

    # --------------------------------------
    # Temperature formatting
    # --------------------------------------

    if [[ "$CPU_TEMP" != "N/A" ]]; then
        CPU_TEMP="${CPU_TEMP}°C"
    fi

    if [[ "$GPU_TEMP" != "N/A" ]]; then
        GPU_TEMP=$(awk -v t="$GPU_TEMP" 'BEGIN {
            printf "%.0f", t
        }')
        GPU_TEMP="${GPU_TEMP}°C"
    fi

    # --------------------------------------
    # Tooltip
    # --------------------------------------

TOOLTIP="CPU: ${CPU_PCT}%
CPU Temp: ${CPU_TEMP}

GPU: ${GPU_PCT}%
GPU Temp: ${GPU_TEMP}"

    # --------------------------------------
    # Adaptive animation speed
    # --------------------------------------

    SPEED=$(awk -v u="$CPU_USAGE" 'BEGIN {
        speed = 0.22 - (u * 0.10)

        if (speed < 0.05)
            speed = 0.05

        printf "%.3f", speed
    }')

    # --------------------------------------
    # Idle detection
    # --------------------------------------

    if awk -v u="$CPU_USAGE" -v t="$IDLE_THRESHOLD" \
        'BEGIN { exit !(u < t) }'; then

        COUNT=$((COUNT + 1))
    else
        COUNT=0
    fi

    # --------------------------------------
    # Animation
    # --------------------------------------

    if (( COUNT >= SLEEP_AFTER )); then

        for frame in "${SLEEP_FRAMES[@]}"; do
            emit_frame "$frame"
            sleep "$SPEED"
        done

    else

        for frame in "${AWAKE_FRAMES[@]}"; do
            emit_frame "$frame"
            sleep "$SPEED"
        done

    fi

    # --------------------------------------
    # Update CPU snapshot
    # --------------------------------------

    prev_active=$active
    prev_total=$total

done
