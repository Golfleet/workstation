#!/bin/bash

# 1. Identificar o diretório onde o script está localizado
BASE_DIR=$(dirname "$(readlink -f "$0")")
PLAYBOOK="zorin18.yml"
PATH_PLAYBOOK="$BASE_DIR/$PLAYBOOK"
DATA_INICIO=$(date '+%d/%m/%Y %H:%M:%S')
INICIO_EPOCH=$(date +%s)

# Garante remoção do arquivo temporário de variáveis mesmo em caso de Ctrl+C ou erro
VARS_FILE=""
cleanup_temp() {
    [[ -n "$VARS_FILE" && -f "$VARS_FILE" ]] && rm -f "$VARS_FILE"
}
trap cleanup_temp EXIT

escape_yaml() {
    printf '%s' "$1" | sed "s/'/''/g"
}

echo "======================================================="
echo "       PADRONIZAÇÃO ESTAÇÃO DE TRABALHO ZORIN 18       "
echo "======================================================="

# 2. Verificar se o arquivo ansible existe no diretório
echo -e "\n[1/5] Verificando arquivos do playbook..."
if [[ ! -f "$PATH_PLAYBOOK" ]]; then
    echo "ERRO: Arquivo $PLAYBOOK não encontrado em $BASE_DIR"
    echo "Certifique-se de que o script shell e o .yml estão na mesma pasta."
    exit 1
fi
echo "OK: Playbook encontrado em $PATH_PLAYBOOK"

# 3. Validar senha de administrador (sudo) antes de chamar o Ansible
echo -e "\n[2/5] Validando permissão de administrador (sudo)..."
SUDO_PASS=""
SUDO_MSG=""
sudo -k
if sudo -n true 2>/dev/null; then
    SUDO_MSG="OK: Permissão sudo sem senha (NOPASSWD) já configurada."
    echo "$SUDO_MSG"
else
    while true; do
        read -s -p "Digite a senha do usuário atual (sudo): " SUDO_PASS
        echo ""
        if [[ -z "$SUDO_PASS" ]]; then
            echo "ERRO: A senha de administrador não pode ficar em branco. Tente novamente."
            continue
        fi
        if printf '%s\n' "$SUDO_PASS" | sudo -S -v 2>/dev/null; then
            SUDO_MSG="OK: Senha de administrador validada com sucesso."
            echo "$SUDO_MSG"
            break
        else
            echo "ERRO: Senha incorreta. Tente novamente."
        fi
    done
fi

# 4. Coleta das entradas com validação de acesso ao repositório (healtcheck.html)
echo -e "\n[3/5] Coletando e validando parâmetros do ambiente..."
get_input() {
    local prompt=$1
    local var_name=$2
    local input=""
    while [[ -z "$input" ]]; do
        read -p "$prompt: " input
        if [[ -z "$input" ]]; then
            echo "ERRO: Este campo é obrigatório. Por favor, preencha."
        fi
    done
    printf -v "$var_name" '%s' "$input"
}

DEFAULT_USER="${SUDO_USER:-$(whoami)}"
while true; do
    read -e -p "Digite o so_user: " -i "$DEFAULT_USER" SO_USER
    if [[ -z "$SO_USER" ]]; then
        echo "ERRO: Este campo é obrigatório. Por favor, preencha."
    elif ! id "$SO_USER" &>/dev/null || [[ ! -d "/home/$SO_USER" ]]; then
        echo "ERRO: Usuário '$SO_USER' não existe ou não possui diretório /home/$SO_USER. Tente novamente."
    else
        echo "OK: Usuário '$SO_USER' validado."
        break
    fi
done

REPO_MSG=""
while true; do
    get_input "Digite a repo_url" REPO_URL
    get_input "Digite a repo_user" REPO_USER

    REPO_PASS=""
    while [[ -z "$REPO_PASS" ]]; do
        read -s -p "Digite a repo_pass: " REPO_PASS
        echo ""
        if [[ -z "$REPO_PASS" ]]; then
            echo "ERRO: A senha do repositório não pode ficar em branco. Tente novamente."
        fi
    done

    echo "Validando acesso em https://$REPO_URL/healtcheck.html ..."
    CHECK_RESULT=$(CHK_URL="$REPO_URL" CHK_USER="$REPO_USER" CHK_PASS="$REPO_PASS" python3 - << 'PYEOF'
import os, base64, urllib.request, urllib.error, re

url = f"https://{os.environ['CHK_URL']}/healtcheck.html"
creds = f"{os.environ['CHK_USER']}:{os.environ['CHK_PASS']}"
token = base64.b64encode(creds.encode()).decode()
headers = {
    "Authorization": f"Basic {token}",
    "User-Agent": "ansible-httpget"
}
req = urllib.request.Request(url, headers=headers)
try:
    with urllib.request.urlopen(req, timeout=10) as resp:
        body = resp.read().decode("utf-8", errors="ignore").strip()
        if re.search(r"\b(up|ok)\b", body, re.IGNORECASE):
            print("OK")
        else:
            print(f"CONTEUDO:{body[:60]}")
except urllib.error.HTTPError as e:
    print(f"HTTP_{e.code}")
except Exception as e:
    print(f"REDE:{e}")
PYEOF
)

    case "$CHECK_RESULT" in
        OK)
            REPO_MSG="OK: Repositório validado com sucesso (https://$REPO_URL/healtcheck.html)."
            echo "$REPO_MSG"
            break
            ;;
        HTTP_401)
            echo "ERRO: Usuário ou senha do repositório incorretos (HTTP 401). Tente novamente."
            ;;
        HTTP_403)
            echo "ERRO: Acesso bloqueado pelo servidor/WAF ou permissão negada em healtcheck.html (HTTP 403). Tente novamente."
            ;;
        HTTP_404)
            echo "ERRO: Arquivo healtcheck.html não encontrado em https://$REPO_URL/healtcheck.html (HTTP 404). Tente novamente."
            ;;
        CONTEUDO:*)
            echo "ERRO: healtcheck.html respondeu HTTP 200, mas sem 'up' ou 'ok' (recebido: '${CHECK_RESULT#CONTEUDO:}'). Tente novamente."
            ;;
        *)
            echo "ERRO: Falha ao conectar em https://$REPO_URL/healtcheck.html ($CHECK_RESULT). Tente novamente."
            ;;
    esac
    echo ""
done

# Resumo para confirmação
echo -e "\n-------------------------------------------------------"
echo "RESUMO DAS CONFIGURAÇÕES:"
echo "-------------------------------------------------------"
echo "Usuário SO: $SO_USER"
echo "URL Repo:   $REPO_URL"
echo "User Repo:  $REPO_USER"
echo "Password:   ********"
echo "Diretório que será excluído: $BASE_DIR"
echo "-------------------------------------------------------"

read -p "Os dados acima estão corretos? (s/n): " CONFIRM
if [[ $CONFIRM != "s" && $CONFIRM != "S" ]]; then
    echo "Operação cancelada pelo usuário."
    exit 0
fi

# 5. Iniciar log completo com cabeçalho e resumo validado
LOG_FILE="/home/$SO_USER/workstation.log"
VERSAO_SO=$(. /etc/os-release 2>/dev/null && echo "$PRETTY_NAME")

cat <<EOF > "$LOG_FILE"
=======================================================
       PADRONIZAÇÃO ESTAÇÃO DE TRABALHO ZORIN 18       
=======================================================
Início:     $DATA_INICIO
Hostname:   $(hostname)
Versão SO:  $VERSAO_SO

[1/5] Verificando arquivos do playbook...
OK: Playbook encontrado em $PATH_PLAYBOOK

[2/5] Validando permissão de administrador (sudo)...
$SUDO_MSG

[3/5] Parâmetros confirmados pelo operador:
$REPO_MSG
-------------------------------------------------------
Usuário SO: $SO_USER
URL Repo:   $REPO_URL
User Repo:  $REPO_USER
Password:   ********
Diretório que será excluído: $BASE_DIR
-------------------------------------------------------

[4/5] Executando padronização via Ansible...
EOF

# Executar o Ansible Playbook (acrescenta toda a saída ao $LOG_FILE)
echo -e "\n[4/5] Executando padronização via Ansible..."

VARS_FILE=$(mktemp /tmp/zorin-vars.XXXXXX.yml)
chmod 600 "$VARS_FILE"
{
    echo "so_user: '$(escape_yaml "$SO_USER")'"
    echo "repo_url: '$(escape_yaml "$REPO_URL")'"
    echo "repo_user: '$(escape_yaml "$REPO_USER")'"
    echo "repo_pass: '$(escape_yaml "$REPO_PASS")'"
    if [[ -n "$SUDO_PASS" ]]; then
        echo "ansible_become_pass: '$(escape_yaml "$SUDO_PASS")'"
    fi
} > "$VARS_FILE"

ANSIBLE_LOG_PATH="$LOG_FILE" ansible-playbook "$PATH_PLAYBOOK" -e "@$VARS_FILE"
ANSIBLE_STATUS=$?
cleanup_temp

# 6. Limpeza de histórico e pasta local + registro final no log
{
    echo ""
    echo "[5/5] Limpando histórico e arquivos locais..."
} | tee -a "$LOG_FILE"

history -c && history -w
rm -rf "$BASE_DIR"

ST_APT_DAILY=$(systemctl is-enabled apt-daily.timer 2>&1)
ST_APT_UPGRADE=$(systemctl is-enabled apt-daily-upgrade.timer 2>&1)
ST_PACKAGEKIT=$(systemctl is-enabled packagekit.service 2>&1)

DATA_FIM=$(date '+%d/%m/%Y %H:%M:%S')
FIM_EPOCH=$(date +%s)
DIFF=$((FIM_EPOCH - INICIO_EPOCH))
TEMPO_EXEC=$(printf '%02dh %02dm %02ds' $((DIFF/3600)) $(((DIFF%3600)/60)) $((DIFF%60)))
ERROS_COUNT=$(grep -c "fatal:" "$LOG_FILE" 2>/dev/null || true)

# Exibido apenas na tela (não vai para o log)
echo ""
echo "--- STATUS DO BLOQUEIO DE ATUALIZAÇÕES ---"
printf "%-25s | %-10s | %s\n" "Serviço" "Status" "O que significa"
echo "--------------------------------------------------------------------------------"
printf "%-25s | %-10s | %s\n" "apt-daily.timer" "$ST_APT_DAILY" "Verificação automática em segundo plano"
printf "%-25s | %-10s | %s\n" "apt-daily-upgrade.timer" "$ST_APT_UPGRADE" "Download/instalação automática de pacotes"
printf "%-25s | %-10s | %s\n" "packagekit.service" "$ST_PACKAGEKIT" "Bloqueio da loja Programas e Atualizador"
echo "--------------------------------------------------------------------------------"

# Exibido na tela e gravado no log
{
    echo "-------------------------------------------------------"
    if [[ $ANSIBLE_STATUS -eq 0 && $ERROS_COUNT -eq 0 ]]; then
        echo "OPERAÇÃO CONCLUÍDA COM SUCESSO"
    else
        echo "OPERAÇÃO FINALIZADA COM ALERTAS/ERROS (tarefas com erro: $ERROS_COUNT | código: $ANSIBLE_STATUS)"
        echo "--- RESUMO DOS ERROS ENCONTRADOS ---"
        grep -B1 "fatal:" "$LOG_FILE" | grep -v "^--$"
    fi
    echo "-------------------------------------------------------"
    echo "Início:            $DATA_INICIO"
    echo "Término:           $DATA_FIM"
    echo "Tempo Execução:    $TEMPO_EXEC"
    echo "Log salvo em:      $LOG_FILE"
    echo "-------------------------------------------------------"
    } | tee -a "$LOG_FILE"

read -p "Deseja reiniciar o sistema agora? (s/n): " REBOOT_CONFIRM
if [[ $REBOOT_CONFIRM == "s" || $REBOOT_CONFIRM == "S" ]]; then
    echo "Reboot: confirmado pelo operador. Reiniciando..." | tee -a "$LOG_FILE"
    sync
    sudo reboot
else
    echo "Reboot: cancelado pelo operador. Lembre-se de reiniciar manualmente." | tee -a "$LOG_FILE"
fi
