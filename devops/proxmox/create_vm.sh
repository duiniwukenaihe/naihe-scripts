#!/bin/bash
set -euo pipefail

# ============================================
# Proxmox VM 快速创建脚本（自动识别本地/远程）
# ============================================

# ===== Proxmox 连接配置 =====
PVE_HOST="192.168.0.200"                  # Proxmox 主机地址
PVE_USER="root"                           # Proxmox 用户名
PVE_PASSWORD=""                  # Proxmox 密码（为空则使用SSH密钥）
PVE_SSH_KEY="~/.ssh/id_rsa"               # 连接 Proxmox 的SSH私钥路径

# ===== VM 配置参数 =====
VM_ID=703
VM_NAME="ubuntu-03"
USERNAME="ubuntu"
PASSWORD="securepassword"

# SSH 配置
enable_ssh_key=true      # true: 启用SSH密钥登录
enable_password=true     # true: 启用密码登录
ssh_private_key_path="${HOME}/.ssh/id_rsa"
ssh_public_key_path="${HOME}/.ssh/id_rsa.pub"

# 等待IP配置
WAIT_IP_TIMEOUT=180      # 等待获取IP的最大超时时间（秒）
WAIT_IP_INTERVAL=5       # 每次检查IP的间隔时间（秒）

# APT源配置
use_china_mirror=true    # true: 使用国内源, false: 使用官方源
china_mirror_url="https://mirrors.aliyun.com/ubuntu"  # 可选: mirrors.tuna.tsinghua.edu.cn, mirrors.ustc.edu.cn

# 其他配置
IMAGE_BASE_URL="https://cloud-images.ubuntu.com/jammy/current"
IMAGE_NAME="jammy-server-cloudimg-amd64.img"
STORAGE="local"
STORAGE_PATH="/var/lib/vz/images"
BRIDGE="vmbr0"
DISK_SIZE="50G"
DISK_FORMAT="qcow2"  # 磁盘格式：qcow2 或 raw
MEMORY=2048
SOCKETS=2
CORES=2

IMAGE_DIR="/var/lib/vz/template/iso"
IMAGE_PATH="${IMAGE_DIR}/${IMAGE_NAME}"
SNIPPETS_DIR="/var/lib/vz/snippets"

# ============================================
# 内部变量（自动设置，无需修改）
# ============================================
REMOTE_MODE=false
PVE_SSH_KEY="${PVE_SSH_KEY/#\~/$HOME}"  # 展开 ~ 符号

# ============================================
# 函数定义
# ============================================

# 检测是否在 Proxmox 主机上
check_is_proxmox() {
    if [[ -f /etc/pve/.version ]] && command -v qm &> /dev/null; then
        return 0
    else
        return 1
    fi
}

# 测试远程连接
test_remote_connection() {
    local test_cmd="echo 'test' && command -v qm"
    
    if [[ -n "${PVE_PASSWORD}" ]]; then
        # 使用密码认证
        if ! command -v sshpass &> /dev/null; then
            echo "✗ 错误：使用密码认证需要安装 sshpass"
            echo "  Ubuntu/Debian: sudo apt-get install sshpass"
            echo "  CentOS/RHEL: sudo yum install sshpass"
            exit 1
        fi
        sshpass -p "${PVE_PASSWORD}" ssh -o StrictHostKeyChecking=no -o ConnectTimeout=5 "${PVE_USER}@${PVE_HOST}" "${test_cmd}" &>/dev/null
    else
        # 使用 SSH 密钥
        if [[ ! -f "${PVE_SSH_KEY}" ]]; then
            echo "✗ 错误：SSH 密钥文件不存在: ${PVE_SSH_KEY}"
            exit 1
        fi
        ssh -i "${PVE_SSH_KEY}" -o StrictHostKeyChecking=no -o ConnectTimeout=5 "${PVE_USER}@${PVE_HOST}" "${test_cmd}" &>/dev/null
    fi
}

# 远程执行命令
remote_exec() {
    local cmd="$1"
    
    if [[ "${REMOTE_MODE}" == "false" ]]; then
        # 本地执行
        eval "${cmd}"
    else
        # 远程执行
        if [[ -n "${PVE_PASSWORD}" ]]; then
            sshpass -p "${PVE_PASSWORD}" ssh -o StrictHostKeyChecking=no "${PVE_USER}@${PVE_HOST}" "${cmd}"
        else
            ssh -i "${PVE_SSH_KEY}" -o StrictHostKeyChecking=no "${PVE_USER}@${PVE_HOST}" "${cmd}"
        fi
    fi
}

# 远程复制文件到 Proxmox
remote_copy_to() {
    local local_file="$1"
    local remote_path="$2"
    
    if [[ "${REMOTE_MODE}" == "false" ]]; then
        cp "${local_file}" "${remote_path}"
    else
        if [[ -n "${PVE_PASSWORD}" ]]; then
            sshpass -p "${PVE_PASSWORD}" scp -o StrictHostKeyChecking=no "${local_file}" "${PVE_USER}@${PVE_HOST}:${remote_path}"
        else
            scp -i "${PVE_SSH_KEY}" -o StrictHostKeyChecking=no "${local_file}" "${PVE_USER}@${PVE_HOST}:${remote_path}"
        fi
    fi
}

# ============================================
# 主程序开始
# ============================================

echo "=== Proxmox VM 快速创建脚本（自动识别模式） ==="
echo ""

# 自动检测执行模式
echo "→ 检测执行环境..."
if check_is_proxmox; then
    echo "✓ 检测到当前主机是 Proxmox 宿主机"
    echo "  执行模式: 本地模式"
    REMOTE_MODE=false
else
    echo "→ 当前主机不是 Proxmox 宿主机"
    echo "  执行模式: 远程模式"
    echo "  目标主机: ${PVE_USER}@${PVE_HOST}"
    
    if [[ -n "${PVE_PASSWORD}" ]]; then
        echo "  认证方式: 密码"
    else
        echo "  认证方式: SSH密钥"
        echo "  密钥路径: ${PVE_SSH_KEY}"
    fi
    
    REMOTE_MODE=true
    
    # 测试远程连接
    echo "→ 测试与 Proxmox 主机的连接..."
    if ! test_remote_connection; then
        echo "✗ 无法连接到 Proxmox 主机或 qm 命令不可用"
        echo "  请检查："
        echo "  1. 主机地址是否正确: ${PVE_HOST}"
        echo "  2. SSH 服务是否运行"
        echo "  3. 认证信息是否正确"
        exit 1
    fi
    echo "✓ 连接成功"
fi

echo ""
echo "=== 创建 VM ${VM_ID} (${VM_NAME}) ==="

# ============================================
# 验证登录配置
# ============================================
if [[ "${enable_ssh_key}" != "true" && "${enable_password}" != "true" ]]; then
    echo "✗ 错误：至少需要启用一种登录方式（SSH密钥或密码）"
    exit 1
fi

# 验证SSH密钥配置
SSH_PUBLIC_KEY=""
if [[ "${enable_ssh_key}" == "true" ]]; then
    echo "→ SSH 密钥登录已启用"
    
    # 检查公钥文件是否存在
    if [[ ! -f "${ssh_public_key_path}" ]]; then
        echo "✗ 公钥文件不存在: ${ssh_public_key_path}"
        echo "请先创建 SSH 密钥对: ssh-keygen -t rsa -b 4096"
        exit 1
    fi
    
    # 检查私钥文件是否存在
    if [[ ! -f "${ssh_private_key_path}" ]]; then
        echo "✗ 私钥文件不存在: ${ssh_private_key_path}"
        echo "请先创建 SSH 密钥对: ssh-keygen -t rsa -b 4096"
        exit 1
    fi
    
    # 读取公钥内容
    SSH_PUBLIC_KEY=$(cat "${ssh_public_key_path}")
    echo "✓ 使用公钥文件: ${ssh_public_key_path}"
fi

# 验证密码配置
if [[ "${enable_password}" == "true" ]]; then
    echo "→ 密码登录已启用"
    
    # 检查密码是否设置
    if [[ -z "${PASSWORD}" ]]; then
        echo "✗ 密码登录已启用，但 PASSWORD 为空"
        echo "请设置 PASSWORD 变量"
        exit 1
    fi
    echo "✓ 密码已设置"
fi

# ============================================
# 检查并下载镜像（保留原有逻辑）
# ============================================
remote_exec "mkdir -p ${IMAGE_DIR}"

if remote_exec "test -f ${IMAGE_PATH} && echo 'exists' || echo 'not_exists'" | grep -q "exists"; then
    echo "✓ 本地镜像存在，校验中..."
    
    REMOTE_SHA256=$(curl -s "${IMAGE_BASE_URL}/SHA256SUMS" | grep "${IMAGE_NAME}" | awk '{print $1}' || true)
    LOCAL_SHA256=$(remote_exec "sha256sum ${IMAGE_PATH} | awk '{print \$1}'")
    
    if [[ -n "${REMOTE_SHA256}" && "${LOCAL_SHA256}" != "${REMOTE_SHA256}" ]]; then
        echo "✗ 校验失败 (本地: ${LOCAL_SHA256:0:16}... 远程: ${REMOTE_SHA256:0:16}...)"
        read -p "重新下载？(y/n): " REDOWNLOAD
        if [[ "${REDOWNLOAD}" == "y" ]]; then
            remote_exec "rm -f ${IMAGE_PATH}"
        else
            echo "使用现有镜像"
        fi
    else
        echo "✓ 校验通过"
    fi
fi

if remote_exec "test -f ${IMAGE_PATH} && echo 'exists' || echo 'not_exists'" | grep -q "not_exists"; then
    echo "→ 下载镜像..."
    remote_exec "wget -q --show-progress -O ${IMAGE_PATH} ${IMAGE_BASE_URL}/${IMAGE_NAME}"
fi

# ============================================
# 检查 VM 是否存在
# ============================================
if remote_exec "qm list | awk '{print \$1}' | grep -qx ${VM_ID} && echo 'exists' || echo 'not_exists'" | grep -q "exists"; then
    echo "✗ VM ${VM_ID} 已存在"
    read -p "删除并重建？(y/n): " DELETE_VM
    if [[ "${DELETE_VM}" == "y" ]]; then
        remote_exec "qm stop ${VM_ID} 2>/dev/null || true"
        sleep 2
        remote_exec "qm destroy ${VM_ID}"
    else
        exit 0
    fi
fi

# ============================================
# 创建 VM
# ============================================
echo "→ 创建 VM ${VM_ID}..."
remote_exec "qm create ${VM_ID} \
    --name ${VM_NAME} \
    --memory ${MEMORY} \
    --sockets ${SOCKETS} \
    --cores ${CORES} \
    --net0 virtio,bridge=${BRIDGE} \
    --ostype l26 >/dev/null"

# ============================================
# 配置 SCSI 控制器（在导入磁盘前）
# ============================================
echo "→ 配置 SCSI 控制器..."
remote_exec "qm set ${VM_ID} --scsihw virtio-scsi-pci >/dev/null"

# ============================================
# 导入磁盘（指定格式）
# ============================================
echo "→ 导入磁盘为 ${DISK_FORMAT} 格式..."
remote_exec "qm importdisk ${VM_ID} ${IMAGE_PATH} ${STORAGE} --format ${DISK_FORMAT} >/dev/null 2>&1"
sleep 3

# 查找导入的磁盘文件
DISK_FILE=$(remote_exec "ls -t ${STORAGE_PATH}/${VM_ID}/vm-${VM_ID}-disk-0.${DISK_FORMAT} 2>/dev/null | head -n1" || echo "")
if [[ -z "${DISK_FILE}" ]]; then
    echo "✗ 找不到磁盘文件: vm-${VM_ID}-disk-0.${DISK_FORMAT}"
    exit 1
fi

DISK_NAME="vm-${VM_ID}-disk-0.${DISK_FORMAT}"
echo "✓ 磁盘导入完成: ${DISK_NAME}"

# ============================================
# 挂载磁盘
# ============================================
echo "→ 挂载系统磁盘..."
remote_exec "qm set ${VM_ID} --scsi0 ${STORAGE}:${VM_ID}/${DISK_NAME} >/dev/null"

# ============================================
# 扩展磁盘大小
# ============================================
echo "→ 扩展磁盘到 ${DISK_SIZE}..."
remote_exec "qm resize ${VM_ID} scsi0 ${DISK_SIZE} >/dev/null"
sleep 2

# ============================================
# 配置启动
# ============================================
# 配置启动顺序
echo "→ 配置启动盘..."
remote_exec "qm set ${VM_ID} --boot c --bootdisk scsi0 >/dev/null"

# ============================================
# 配置 Cloud-Init
# ============================================
# 添加 Cloud-Init 驱动器
echo "→ 添加 Cloud-Init 驱动器..."
remote_exec "qm set ${VM_ID} --ide2 ${STORAGE}:cloudinit >/dev/null"

# 设置用户名
echo "→ 配置登录用户..."
remote_exec "qm set ${VM_ID} --ciuser ${USERNAME} >/dev/null"

# 如果启用密码登录，设置密码
if [[ "${enable_password}" == "true" ]]; then
    echo "→ 设置用户密码..."
    remote_exec "qm set ${VM_ID} --cipassword '${PASSWORD}' >/dev/null"
fi

# 创建 snippets 目录
remote_exec "mkdir -p ${SNIPPETS_DIR}; chmod 755 ${SNIPPETS_DIR}"

# 准备更换源的命令（如果启用）
APT_SOURCE_COMMANDS=""
if [[ "${use_china_mirror}" == "true" ]]; then
    echo "→ 配置国内镜像源: ${china_mirror_url}"
    APT_SOURCE_COMMANDS="  - sed -i 's|http://archive.ubuntu.com/ubuntu|${china_mirror_url}|g' /etc/apt/sources.list
  - sed -i 's|http://security.ubuntu.com/ubuntu|${china_mirror_url}|g' /etc/apt/sources.list
  - apt-get update"
fi

# 构建用户配置
CLOUD_INIT_USER_FILE="${SNIPPETS_DIR}/vm-${VM_ID}-cloud-init-user.yml"

# 构建 SSH 公钥配置（如果启用）
SSH_KEY_CONFIG=""
if [[ "${enable_ssh_key}" == "true" ]]; then
    echo "→ 配置 SSH 公钥..."
    SSH_KEY_CONFIG="    ssh_authorized_keys:
      - ${SSH_PUBLIC_KEY}"
fi

# 确定 ssh_pwauth 和 SSH 配置
if [[ "${enable_password}" == "true" ]]; then
    SSH_PWAUTH="true"
    PASSWORD_AUTH_CONFIG="  - sed -i 's/^#*PasswordAuthentication.*/PasswordAuthentication yes/' /etc/ssh/sshd_config"
else
    SSH_PWAUTH="false"
    PASSWORD_AUTH_CONFIG="  - sed -i 's/^#*PasswordAuthentication.*/PasswordAuthentication no/' /etc/ssh/sshd_config"
fi

# 创建本地临时 Cloud-Init 用户配置文件
TEMP_CLOUD_INIT="/tmp/vm-${VM_ID}-cloud-init-user.yml"
cat > "${TEMP_CLOUD_INIT}" << EOF
#cloud-config
timezone: Asia/Shanghai

# 自动扩展根分区和文件系统
growpart:
  mode: auto
  devices: ['/']
  ignore_growroot_disabled: false

resize_rootfs: true

users:
  - name: ${USERNAME}
${SSH_KEY_CONFIG}
    sudo: ALL=(ALL) NOPASSWD:ALL
    shell: /bin/bash
    lock_passwd: false

ssh_pwauth: ${SSH_PWAUTH}
disable_root: false

package_update: true
package_upgrade: true
packages:
  - qemu-guest-agent
  - openssh-server
  - net-tools
  - cloud-guest-utils

runcmd:
${APT_SOURCE_COMMANDS}
  - systemctl enable qemu-guest-agent
  - systemctl start qemu-guest-agent
${PASSWORD_AUTH_CONFIG}
  - sed -i 's/^#*PubkeyAuthentication.*/PubkeyAuthentication yes/' /etc/ssh/sshd_config
  - systemctl restart sshd
EOF

# 上传 Cloud-Init 配置文件
echo "→ 上传 Cloud-Init 配置..."
remote_copy_to "${TEMP_CLOUD_INIT}" "${CLOUD_INIT_USER_FILE}"
remote_exec "chmod 644 ${CLOUD_INIT_USER_FILE}"
rm -f "${TEMP_CLOUD_INIT}"

# 应用自定义 cloud-init 配置
remote_exec "qm set ${VM_ID} --cicustom 'user=${STORAGE}:snippets/vm-${VM_ID}-cloud-init-user.yml' >/dev/null"

echo "✓ Cloud-Init 配置完成（包含自动扩展根分区）"

# 配置网络（DHCP）
echo "→ 配置网络 (DHCP)..."
remote_exec "qm set ${VM_ID} --ipconfig0 ip=dhcp >/dev/null"

# ============================================
# 其他配置
# ============================================
# 启用串口控制台
echo "→ 启用串口控制台..."
remote_exec "qm set ${VM_ID} --serial0 socket --vga serial0 >/dev/null"

# 启用 QEMU Guest Agent
echo "→ 启用 Guest Agent..."
remote_exec "qm set ${VM_ID} --agent enabled=1 >/dev/null"

# ============================================
# 验证配置
# ============================================
echo ""
echo "→ 验证磁盘配置..."
DISK_CONFIG=$(remote_exec "grep '^scsi0:' /etc/pve/qemu-server/${VM_ID}.conf")
echo "  ${DISK_CONFIG}"

if echo "${DISK_CONFIG}" | grep -q "size=50G"; then
    echo "✓ 磁盘大小验证成功: 50G"
else
    echo "⚠ 警告: 磁盘大小可能未正确设置"
    CURRENT_SIZE=$(echo "${DISK_CONFIG}" | grep -oP 'size=\K[^,]+' || echo "未知")
    echo "  当前大小: ${CURRENT_SIZE}"
    echo "  期望大小: ${DISK_SIZE}"
fi

echo ""
echo "=== 配置摘要 ==="
if [[ "${REMOTE_MODE}" == "true" ]]; then
    echo "执行模式: 远程执行"
    echo "Proxmox 主机: ${PVE_HOST}"
else
    echo "执行模式: 本地执行"
fi
echo "VM ID: ${VM_ID}"
echo "VM 名称: ${VM_NAME}"
echo "用户名: ${USERNAME}"
echo "时区: Asia/Shanghai (东八区)"

if [[ "${use_china_mirror}" == "true" ]]; then
    echo "APT 源: ${china_mirror_url}"
else
    echo "APT 源: 官方源"
fi

echo ""
echo "登录方式配置:"
if [[ "${enable_ssh_key}" == "true" ]]; then
    echo "  ✓ SSH 密钥登录: 已启用"
    echo "    公钥文件: ${ssh_public_key_path}"
    echo "    私钥文件: ${ssh_private_key_path}"
fi

if [[ "${enable_password}" == "true" ]]; then
    echo "  ✓ 密码登录: 已启用"
    echo "    密码: ${PASSWORD}"
else
    echo "  ✗ 密码登录: 已禁用"
fi

echo ""
echo "内存: ${MEMORY} MB"
echo "CPU: ${SOCKETS} 插槽 × ${CORES} 核心"
echo "磁盘: ${DISK_SIZE} (${DISK_FORMAT})"
echo "软件包: qemu-guest-agent, openssh-server, net-tools, cloud-guest-utils"
echo "等待IP超时: ${WAIT_IP_TIMEOUT} 秒"
echo "检查间隔: ${WAIT_IP_INTERVAL} 秒"
echo "Cloud-Init 配置: ${CLOUD_INIT_USER_FILE}"

read -p "现在启动 VM？(y/n): " START_VM
if [[ "${START_VM}" == "y" ]]; then
    remote_exec "qm start ${VM_ID}"
    echo "✓ VM 已启动"
    echo ""
    echo "→ 等待 VM 获取 IP 地址（最多等待 ${WAIT_IP_TIMEOUT} 秒，每 ${WAIT_IP_INTERVAL} 秒检查一次）..."
    
    # 等待获取IP地址
    ELAPSED=0
    VM_IP=""
    while [[ ${ELAPSED} -lt ${WAIT_IP_TIMEOUT} ]]; do
        sleep ${WAIT_IP_INTERVAL}
        ELAPSED=$((ELAPSED + WAIT_IP_INTERVAL))
        
        # 尝试获取IP
        NETWORK_INFO=$(remote_exec "qm guest cmd ${VM_ID} network-get-interfaces 2>/dev/null || echo ''")
        
        if [[ -n "${NETWORK_INFO}" ]]; then
            # 提取IPv4地址（排除127.0.0.1）
            VM_IP=$(echo "${NETWORK_INFO}" | grep -oP '"ip-address"\s*:\s*"\K[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+' | grep -v "127.0.0.1" | head -n1 || echo "")
            
            if [[ -n "${VM_IP}" ]]; then
                echo "✓ VM IP 地址: ${VM_IP} (等待时间: ${ELAPSED}秒)"
                break
            fi
        fi
        
        echo "  等待中... (${ELAPSED}/${WAIT_IP_TIMEOUT}秒)"
    done
    
    if [[ -z "${VM_IP}" ]]; then
        echo "✗ 超时: 未能在 ${WAIT_IP_TIMEOUT} 秒内获取到 IP 地址"
        echo "  请稍后手动检查: qm guest cmd ${VM_ID} network-get-interfaces"
    else
        echo ""
        echo "=== VM 已就绪 ==="
        echo "IP 地址: ${VM_IP}"
        echo ""
        echo "连接方式:"
        
        if [[ "${enable_ssh_key}" == "true" ]]; then
            echo "  使用 SSH 密钥:"
            echo "    ssh ${USERNAME}@${VM_IP} -i ${ssh_private_key_path}"
            echo ""
        fi
        
        if [[ "${enable_password}" == "true" ]]; then
            echo "  使用密码:"
            echo "    ssh ${USERNAME}@${VM_IP}"
            echo "    密码: ${PASSWORD}"
        fi
        
        echo ""
        echo "验证磁盘大小:"
        echo "  ssh ${USERNAME}@${VM_IP} 'df -h'"
        echo "  ssh ${USERNAME}@${VM_IP} 'lsblk'"
    fi
fi

echo ""
echo "=== 脚本执行完成 ==="
echo "注意: Cloud-Init 配置文件保存在: ${CLOUD_INIT_USER_FILE}"
echo "      删除 VM 时此文件不会自动删除，如需清理请手动删除"
