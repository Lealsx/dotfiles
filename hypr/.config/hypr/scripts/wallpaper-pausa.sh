#!/usr/bin/env bash
# =============================================================
#  wallpaper-pausa.sh — pausa ou toca o vídeo do papel de parede
# =============================================================
#    wallpaper-pausa.sh auto   → decide sozinho:
#        todas as telas com janelas        → pausa na hora (quase não se vê)
#        Spotify pausado/fechado (álbum)   → o vinil FREIA e entra na capa
#        senão                             → o vinil sai da capa e pega velocidade
#  Quem desenha o disco entrando e saindo da capa é o Quickshell (shell.qml);
#  sem ele rodando, o vinil só freia.
#    wallpaper-pausa.sh pausar | frear | tocar
#  Chamado pelo efeitos.lua (a cada abrir/fechar/mover janela e troca de área),
#  pelo wallpaper.sh (logo depois de trocar o vídeo do fundo) e pelo
#  musica-tema.sh (play/pause no Spotify e troca de álbum).
#  Fala com o mpv pelo "socket" criado no wallpaper.sh.
# =============================================================
SOCKET="$XDG_RUNTIME_DIR/mpvpaper.sock"
MUSICA="$HOME/.cache/musica"
[ -S "$SOCKET" ] || exit 0          # vídeo não está rodando (ex.: modo economia)

modo="$1"
if [ "$modo" = "auto" ]; then
    # áreas de trabalho visíveis (uma por tela) e quantas janelas cada uma tem
    vazia=$(hyprctl -j monitors | python3 -c '
import sys, json, subprocess
areas = {w["id"]: w["windows"] for w in json.loads(subprocess.run(
    ["hyprctl", "-j", "workspaces"], capture_output=True, text=True).stdout)}
print(any(areas.get(m["activeWorkspace"]["id"], 0) == 0 for m in json.load(sys.stdin)))')
    if [ "$vazia" != "True" ]; then
        modo=pausar
    elif [ ! -e "$MUSICA/desligado" ] && [ -f "$MUSICA/album/wallpaper.mp4" ] \
         && [ "$(playerctl -p spotify status 2>/dev/null)" != "Playing" ]; then
        modo=frear                  # fundo do álbum, mas a música está parada
    else
        modo=tocar
    fi
fi

case "$modo" in
    pausar|frear|tocar) ;;
    *) echo "uso: $0 auto|pausar|frear|tocar"; exit 1 ;;
esac

python3 - "$SOCKET" "$modo" 2>/dev/null <<'PY'
import json, os, socket, subprocess, sys, time

caminho, modo = sys.argv[1:]
s = socket.socket(socket.AF_UNIX)
s.settimeout(2)
s.connect(caminho)
linhas = s.makefile("r")

def mpv(*comando):
    s.sendall((json.dumps({"command": comando, "request_id": 7}) + "\n").encode())
    while True:                                   # pula os avisos (eventos) do mpv
        r = json.loads(linhas.readline())
        if r.get("request_id") == 7 and "error" in r:
            return r.get("data")

# O último pedido vence: se outro chegar no meio da freada, este para
VEZ = os.environ["XDG_RUNTIME_DIR"] + "/vinil.vez"
with open(VEZ, "w") as f:
    f.write(str(os.getpid()))

def minha_vez():
    with open(VEZ) as f:
        return f.read() in ("", str(os.getpid()))

def acelerar(ate, duracao):
    """Muda a velocidade do vídeo aos poucos. False = outro pedido assumiu."""
    de, passos = mpv("get_property", "speed") or 1, 24
    for i in range(1, passos + 1):
        if not minha_vez():
            return False
        mpv("set_property", "speed", round(de + (ate - de) * i / passos, 3))
        time.sleep(duracao / passos)
    return True

def quickshell(*args):
    """Pede algo ao widget; devolve a resposta ("" se ele não estiver rodando)."""
    try:
        return subprocess.run(["qs", "-c", "musica", "ipc", "call", "musica", *args],
                              capture_output=True, text=True, timeout=2).stdout.strip()
    except (OSError, subprocess.TimeoutExpired):
        return ""

parado = mpv("get_property", "pause")
if modo == "pausar":
    mpv("set_property", "pause", True)
    mpv("set_property", "speed", 1)
elif modo == "tocar":
    if quickshell("tirar") == "true":             # estava na capa: espera o disco sair
        mpv("set_property", "pause", True)
        parado = True
        time.sleep(0.95)
        if not minha_vez():
            sys.exit()
    if parado:
        mpv("set_property", "speed", 0.1)
        mpv("set_property", "pause", False)
    if (mpv("get_property", "speed") or 1) < 1:
        acelerar(1, 1.0)
else:  # frear
    # no meio da transição "trocando o disco"? deixa terminar antes
    # (parar nela deixaria a capa do álbum antigo na tela)
    while (mpv("get_property", "path") or "").endswith("transicao.mp4"):
        if not minha_vez():
            sys.exit()
        mpv("set_property", "speed", 1)
        mpv("set_property", "pause", False)
        time.sleep(0.2)
    if not mpv("get_property", "pause"):
        if not acelerar(0.08, 1.4):
            sys.exit()
        mpv("set_property", "pause", True)
    # ângulo em que o disco parou: uma volta (360°) = 4 s de vídeo, a 24 quadros/s
    album = os.path.realpath(os.path.expanduser("~/.cache/musica/album"))
    if minha_vez() and (mpv("get_property", "path") or "").endswith("/album/wallpaper.mp4"):
        quadro = round((mpv("get_property", "time-pos") or 0) * 24)
        quickshell("guardar", str(quadro / 24 / 4 * 360 % 360), album)
PY
