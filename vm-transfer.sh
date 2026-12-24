#!/bin/bash

usage() {
    echo "Использование: $0 --old-id ID --new-id ID --source IP"
    echo "Пример: $0 --old-id 100 --new-id 101 --source 192.168.1.100"
    echo ""
    echo "Требования перед запуском:"
    echo "1. Исходная ВМ должна быть выключена"
    echo "2. Достаточно свободного места"
    echo "3. Есть пароли от рута или ssh-ключи добавлены"
    echo "4. Пути для монтирования можно поменять в самом скрипте"
    exit "${1:-1}"
}

old_vm_id=""
new_vm_id=""
source_ip=""

while [[ $# -gt 0 ]]; do
    [[ "$1" == -h || "$1" == --help ]] && usage 0
    if [[ $# -lt 2 || "$2" == --* ]]; then
        echo "ОШИБКА: пропущено значение для $1" >&2
        usage
    fi
    case "$1" in
        --old-id) old_vm_id="$2"; shift 2 ;;
        --new-id) new_vm_id="$2"; shift 2 ;;
        --source) source_ip="$2"; shift 2 ;;
        *) echo "ОШИБКА: неизвестный параметр '$1'" >&2; usage ;;
    esac
done

#проверяем, что все аргументы на месте
if [[ -z "$old_vm_id" || -z "$new_vm_id" || -z "$source_ip" ]]; then
    echo "ОШИБКА: не указаны обязательные параметры"
    usage
fi

if ! [[ "$source_ip" =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}$ ]]; then
    echo "ОШИБКА: source должен быть IP адресом"
    exit 1
fi

IFS=. read -ra octets <<< "$source_ip"
for octet in "${octets[@]}"; do
    if (( 10#$octet > 255 )); then
        echo "ОШИБКА: неверный IP адрес $source_ip" >&2
        exit 1
    fi
done

if ! [[ "$old_vm_id" =~ ^[0-9]+$ ]]; then
    echo "ОШИБКА: old-id должен быть числом"
    exit 1
fi

if ! [[ "$new_vm_id" =~ ^[0-9]+$ ]]; then
    echo "ОШИБКА: new-id должен быть числом"
    exit 1
fi

#пути для монтирования
IMAGES_MOUNT="/mount/path/to/images"
QEMU_MOUNT="/mount/path/to/qemu"

#локальные пути
LOCAL_IMAGES_DIR="/var/lib/vz/images/${new_vm_id}"
LOCAL_CONF_DIR="/etc/pve/qemu-server"
LOCAL_CONF_FILE="${LOCAL_CONF_DIR}/${new_vm_id}.conf"

if [[ -e "$LOCAL_CONF_FILE" || -e "$LOCAL_IMAGES_DIR" ]]; then
    echo "ОШИБКА: ВМ с айди $new_vm_id уже существует"
    exit 1
fi

mkdir -p "$IMAGES_MOUNT" "$QEMU_MOUNT" || exit 1
if mountpoint -q "$IMAGES_MOUNT" || mountpoint -q "$QEMU_MOUNT"; then
    echo "ОШИБКА: точка монтирования уже занята" >&2
    exit 1
fi

images_mounted=false
qemu_mounted=false
cleanup() {
    if $qemu_mounted; then
        fusermount -uz "$QEMU_MOUNT"
    fi
    if $images_mounted; then
        fusermount -uz "$IMAGES_MOUNT"
    fi
}

trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

echo "монтируем образы дисков с $source_ip..."
if ! sshfs "root@$source_ip:/var/lib/vz/images/$old_vm_id/" "$IMAGES_MOUNT" -o ro,uid=1000,gid=1000; then
    echo "ОШИБКА: не удалось смонтировать образы дисков" >&2
    exit 1
fi
images_mounted=true

echo "монтируем конфигурации с $source_ip..."
if ! sshfs "root@$source_ip:/etc/pve/qemu-server/" "$QEMU_MOUNT" -o ro,uid=1000,gid=1000; then
    echo "ОШИБКА: не удалось смонтировать конфигурации" >&2
    exit 1
fi
qemu_mounted=true

if ! config=$(cat "$QEMU_MOUNT/$old_vm_id.conf") || [[ -z "$config" ]]; then
    echo "ОШИБКА: не удалось прочитать конфигурацию $old_vm_id.conf" >&2
    exit 1
fi

#ищем все диски
disk_files=()
while IFS= read -r -d $'\0' file; do
    disk_files+=("$file")
done < <(find "$IMAGES_MOUNT" -type f \( \
    -name "*.qcow2" -o \
    -name "*.qcow" -o \
    -name "*.raw" -o \
    -name "*.img" -o \
    -name "*.vmdk" -o \
    -name "*.vdi" -o \
    -name "*.vhd" -o \
    -name "*.vhdx" \
\) -print0)

if [[ ${#disk_files[@]} -eq 0 ]]; then
    echo "не найдено ни одного диска" >&2
    exit 1
fi

mkdir -p "$(dirname "$LOCAL_IMAGES_DIR")" || exit 1
mkdir "$LOCAL_IMAGES_DIR" || exit 1

disk_files_count=${#disk_files[@]}

for i in "${!disk_files[@]}"; do
    disk_path="${disk_files[$i]}"
    disk_name=$(basename "$disk_path")

    new_disk_name="${disk_name//vm-$old_vm_id-/vm-$new_vm_id-}"
    if [[ "$disk_name" != *.raw ]]; then
        new_disk_name="${new_disk_name%.*}.qcow2"
    fi

    target="$LOCAL_IMAGES_DIR/$new_disk_name"
    if [[ -e "$target" || -L "$target" ]]; then
        echo "ОШИБКА: файл $target уже существует" >&2
        exit 1
    fi

    echo "диск $((i+1))/$disk_files_count: $disk_name → $new_disk_name"
    if [[ "$disk_name" == *.raw ]]; then
        cp "$disk_path" "$target" || exit 1
    elif ! qemu-img convert -p "$disk_path" -O qcow2 "$target"; then
        echo "не удалось конвертировать $disk_name в qcow2" >&2
        exit 1
    fi

    old_path=":$old_vm_id/$disk_name"
    new_path=":$new_vm_id/$new_disk_name"
    config=${config//"$old_path"/"$new_path"}
done

if ! (set -o noclobber; printf '%s\n' "$config" > "$LOCAL_CONF_FILE"); then
    echo "ОШИБКА: не удалось записать конфигурацию" >&2
    exit 1
fi

echo "ВМ $old_vm_id перенесена в $new_vm_id"

echo "скопированные диски:"
ls -lh "$LOCAL_IMAGES_DIR/"

echo ""
echo "конфигурация:"
ls -lh "$LOCAL_CONF_FILE"

echo ""

echo "перед запуском ВМ проверьте пути к дискам в $LOCAL_CONF_FILE"
