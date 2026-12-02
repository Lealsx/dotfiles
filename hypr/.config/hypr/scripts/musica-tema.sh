#!/usr/bin/env bash
# =============================================================
#  musica-tema.sh — o sistema muda com o álbum que toca no Spotify
# =============================================================
#    musica-tema.sh            → fica escutando o Spotify (iniciado pelo Hyprland)
#    musica-tema.sh alternar   → liga/desliga o tema musical (Super + Shift + W)
#
#  Quando o Spotify troca de ÁLBUM (mesma capa = não refaz nada):
#   1) baixa a capa do álbum
#   2) musica-wallpaper.py monta o papel de parede animado (capa + vinil girando),
#      a transição "trocando o disco" e calcula a COR DOMINANTE da capa
#   3) matugen gera as cores do sistema a partir da cor dominante e escreve os
#      arquivos "cores" de cada app
#      (modelos em ~/.config/matugen/modelos)
#   4) recarrega Hyprland (bordas), Waybar, kitty e a Central (SwayNC) e troca o papel de parede
#  Spotify fechado/parado → fica o último álbum.
#
#  Quando troca a MÚSICA (mesmo sem trocar de álbum), animações rápidas,
#  que acontecem uma vez só (não pesam):
#   - cartão "Tocando agora" com a capa, deslizando pela direita (SwayNC)
#   - pulso de luz na borda da janela ativa, na cor do álbum
#  Play/pause → o vinil pega velocidade ou freia (wallpaper-pausa.sh).
#  Desligado → volta o tema Muzan (cores-muzan.* e o papel de parede normal).
# =============================================================

CACHE="$HOME/.cache/musica"
LOG="$CACHE/log"                  # registro do que aconteceu (para investigar problemas)
ALBUM="$CACHE/album"              # papel de parede do álbum atual (vídeo + imagem)
ULTIMO="$CACHE/ultimo"            # URL da última capa aplicada
DESLIGADO="$CACHE/desligado"      # existe = tema musical desligado
SCRIPTS="$HOME/.config/hypr/scripts"
mkdir -p "$CACHE"

registrar() {   # escreve uma linha no log (guarda só as últimas 300)
    echo "$(date '+%d/%m %H:%M:%S') $*" >> "$LOG"
    if [ "$(wc -l < "$LOG")" -gt 300 ]; then
        tail -n 200 "$LOG" > "$LOG.tmp" && mv "$LOG.tmp" "$LOG"
    fi
    return 0   # registrar nunca "falha" (senão quem chamou acha que deu erro)
}

# Arquivos de cores de cada app: <arquivo que o app lê>:<padrão Muzan>
PARES=(
    "$HOME/.config/waybar/cores.css:$HOME/.config/waybar/cores-muzan.css"
    "$HOME/.config/rofi/cores.rasi:$HOME/.config/rofi/cores-muzan.rasi"
    "$HOME/.config/kitty/cores.conf:$HOME/.config/kitty/cores-muzan.conf"
    "$HOME/.config/swaync/cores.css:$HOME/.config/swaync/cores-muzan.css"
    "$HOME/.config/quickshell/musica/cores.json:$HOME/.config/quickshell/musica/cores-muzan.json"
)

# Volta as cores do Muzan (o Hyprland usa cores-muzan.lua quando cores.lua não existe)
cores_muzan() {
    rm -f "$HOME/.config/hypr/cores.lua"
    for par in "${PARES[@]}"; do cp "${par#*:}" "${par%%:*}"; done
}

# Garante que os arquivos de cores existem (senão a Waybar reclama)
for par in "${PARES[@]}"; do
    [ -f "${par%%:*}" ] || cp "${par#*:}" "${par%%:*}"
done

# Faz os apps lerem as cores novas
aplicar_cores() {
    hyprctl reload config-only >/dev/null   # bordas e brilho (sem mexer nos monitores)
    # a Waybar relê o cores.css sozinha (reload_style_on_change no config.jsonc);
    # não usar SIGUSR2 aqui: ele reinicia a barra inteira e ela pisca
    pkill -SIGUSR1 -x kitty                 # recarrega as cores dos terminais abertos
    swaync-client -rs >/dev/null 2>&1       # Central de controle e notificações
    # o Quickshell (barras e nome da música no fundo) relê o cores.json sozinho
    # o Rofi lê as cores sozinho cada vez que abre
}

# Gera papel de parede + cores a partir de uma capa já baixada ($CACHE/capa.png)
gerar() {
    # Cada álbum ganha uma pasta própria (album-<número>) e "album" é um ATALHO
    # para a pasta atual. Trocar o atalho é instantâneo e nunca fica pela metade:
    # o papel de parede sempre encontra um álbum completo.
    local nova="$CACHE/album-$(date +%s%N)"
    # o gerador devolve a COR DOMINANTE da capa (ex.: #a86668)
    local cor
    cor=$("$SCRIPTS/musica-wallpaper.py" "$CACHE/capa.png" "$nova") \
        || { registrar "ERRO ao gerar o papel de parede"; rm -rf "$nova"; return 1; }
    [ -f "$nova/wallpaper.png" ] && [ -f "$nova/wallpaper.mp4" ] \
        || { registrar "ERRO: papel de parede incompleto"; rm -rf "$nova"; return 1; }
    echo "$cor" > "$nova/cor"
    # transição "trocando o disco" do álbum antigo para o novo (se houver antigo)
    if [ -f "$ALBUM/fundo.png" ]; then
        "$SCRIPTS/musica-wallpaper.py" --transicao "$ALBUM" "$nova" \
            || registrar "aviso: transição falhou (segue sem ela)"
    fi
    # troca o atalho de uma vez (ln + mv -T é atômico)
    [ -d "$ALBUM" ] && [ ! -L "$ALBUM" ] && mv "$ALBUM" "$CACHE/album-antigo-pasta"
    ln -sfn "$nova" "$CACHE/album.atalho" && mv -T "$CACHE/album.atalho" "$ALBUM"
    # apaga pastas velhas, mantendo a atual e a anterior (o vídeo pode ainda estar lendo)
    ls -1dt "$CACHE"/album-* 2>/dev/null | tail -n +3 | xargs -r rm -rf
    rm -rf "$CACHE/album.novo" "$CACHE/album.antigo"
    cores_do_album "$cor"
    registrar "álbum gerado: $(basename "$nova") cor $cor"
}

# Manda um comando para o mpv do papel de parede (JSON pelo socket)
mpv_comando() {
    python3 -c '
import socket, sys, json, os
s = socket.socket(socket.AF_UNIX)
s.connect(os.environ["XDG_RUNTIME_DIR"] + "/mpvpaper.sock")
s.sendall((json.dumps({"command": sys.argv[1:]}) + "\n").encode())
s.recv(4096)
' "$@" 2>/dev/null
}

# Troca o papel de parede: com o vídeo rodando, toca a transição UMA vez e
# emenda no loop novo, sem reiniciar o player; senão, reinicia pelo wallpaper.sh
trocar_fundo() {
    local socket="$XDG_RUNTIME_DIR/mpvpaper.sock"
    if [ -S "$socket" ] && pgrep -x mpvpaper >/dev/null && [ -f "$ALBUM/transicao.mp4" ] \
       && [ ! -e "$HOME/.cache/hypr-economia" ]; then
        # replace = toca já | append = entra na fila | loop-file só vale para aquele arquivo
        mpv_comando loadfile "$ALBUM/transicao.mp4" replace -1 "loop-file=no"
        mpv_comando loadfile "$ALBUM/wallpaper.mp4" append -1 "loop-file=inf"
        # música pausada? a transição toca mesmo assim e depois o vinil para
        ( sleep 0.3; "$SCRIPTS/wallpaper-pausa.sh" auto ) >/dev/null 2>&1 8>&- 9>&- &
    else
        setsid "$SCRIPTS/wallpaper.sh" >/dev/null 2>&1 8>&- 9>&-
    fi
}

# Cores do sistema a partir da cor dominante ("scheme-content" fica fiel a ela)
cores_do_album() {
    matugen color hex "$1" -m dark -t scheme-content -q
}

# ---------- "último pedido vence" ----------
# Quem ESCUTA o Spotify só anota o álbum mais recente em $PEDIDO e acorda o
# "ajudante". O ajudante espera você parar de pular músicas, gera SÓ o álbum
# mais recente e, ao terminar, confere de novo (você pode ter pulado de novo
# enquanto ele gerava). Assim quem escuta nunca fica travado gerando vídeo,
# e pular várias músicas rápido termina sempre no álbum certo.
PEDIDO="$CACHE/pedido"

ajudante() {
    exec 8>"$CACHE/ajudante.lock"
    flock -n 8 || return          # já tem um ajudante trabalhando
    while true; do
        sleep 1.5                 # espera parar de pular
        local alvo
        alvo=$(cat "$PEDIDO" 2>/dev/null)
        if [ -z "$alvo" ] || [ "$alvo" = "$(cat "$ULTIMO" 2>/dev/null)" ]; then
            # nada novo: solta a trava e confere uma última vez (um pedido pode
            # ter chegado bem agora, enquanto outro ajudante não podia entrar)
            flock -u 8
            alvo=$(cat "$PEDIDO" 2>/dev/null)
            [ -z "$alvo" ] || [ "$alvo" = "$(cat "$ULTIMO" 2>/dev/null)" ] && return
            flock -n 8 || return
            continue
        fi
        [ -e "$DESLIGADO" ] || novo_album "$alvo"
        [ -e "$DESLIGADO" ] && echo "$alvo" > "$ULTIMO"
    done
}

novo_album() {
    local url="$1"
    registrar "novo álbum: $url"
    curl -sf --max-time 15 -o "$CACHE/capa.jpg" "$url" || { registrar "ERRO ao baixar a capa"; return; }
    nice -n 15 ffmpeg -v error -y -i "$CACHE/capa.jpg" "$CACHE/capa.png" || return
    # pulou de álbum enquanto baixava? deixa o próximo giro do ajudante cuidar
    [ "$url" = "$(cat "$PEDIDO" 2>/dev/null)" ] || { registrar "pulou para outro álbum durante o download"; return; }
    gerar || return
    echo "$url" > "$ULTIMO"
    trocar_fundo      # a transição e as cores novas começam juntas
    aplicar_cores   # troca o vídeo do fundo
}

# Baixa a capa pequena (cartão e miniatura da barra); de novo só se mudou
baixar_cartao() {
    [ "$1" = "$(cat "$CACHE/cartao.url" 2>/dev/null)" ] && return
    curl -sf --max-time 10 -o "$CACHE/cartao.jpg" "$1" && echo "$1" > "$CACHE/cartao.url"
}

# Cartão "Tocando agora" + pulso na borda da janela ativa
troca_de_musica() {
    local url="$1" musica="$2" artista="$3" album="$4"
    baixar_cartao "$url"
    pkill -RTMIN+9 -x waybar      # só atualiza a miniatura da capa (não reinicia a barra)
    # -a: nome do app (o SwayNC usa para não guardar o cartão no histórico)
    # synchronous: um cartão novo SUBSTITUI o anterior, em vez de empilhar
    notify-send -a "Tocando agora" -i "$CACHE/cartao.jpg" -t 5000 \
        -h string:x-canonical-private-synchronous:musica \
        "$musica" "$artista · $album"

    # pulso: a borda acende numa cor clara e volta à cor normal
    local claro destaque
    claro=$(sed -n 's/.*claro *= *"\(.*\)".*/\1/p' "$HOME/.config/hypr/cores.lua" 2>/dev/null)
    destaque=$(sed -n 's/.*destaque *= *"\(.*\)".*/\1/p' "$HOME/.config/hypr/cores.lua" 2>/dev/null)
    hyprctl dispatch "hl.dsp.window.set_prop({ prop = \"active_border_color\", value = \"rgba(${claro:-ffd9c7}ff) rgba(${destaque:-e3123b}ff) 45deg\" })" >/dev/null 2>&1
    sleep 0.6
    hyprctl dispatch 'hl.dsp.window.set_prop({ prop = "active_border_color", value = "unset" })' >/dev/null 2>&1
}

if [ "$1" = "alternar" ]; then
    if [ -e "$DESLIGADO" ]; then
        rm -f "$DESLIGADO"
        [ -f "$ALBUM/cor" ] && cores_do_album "$(cat "$ALBUM/cor")"
        msg="Ligado: papel de parede e cores seguem o álbum do Spotify."
    else
        touch "$DESLIGADO"
        cores_muzan
        msg="Desligado: voltou o tema Muzan."
    fi
    aplicar_cores
    # bloco do Spotify na barra: some com o tema ligado e volta com ele desligado
    # (ao perder o playerctl/cava, os scripts da barra conferem o tema de novo)
    pkill -f '^playerctl --player=spotify --follow'
    pkill -f '^cava -p .*/waybar/cava.conf'
    pkill -RTMIN+9 -x waybar
    qs -c musica ipc call musica atualizar >/dev/null 2>&1      # mostra/esconde o nome da música
    setsid "$SCRIPTS/wallpaper.sh" >/dev/null 2>&1 8>&- 9>&-   # não herda as travas (flock)
    notify-send -i spotify "Tema musical" "$msg"
    exit 0
fi

# ---------- modo escuta (uma instância só) ----------
# Travas: descritor 9 = quem escuta; 8 = o ajudante. Os programas abertos
# daqui (ex.: o papel de parede) recebem "8>&- 9>&-" para não herdá-las —
# senão elas ficariam presas neles e o tema musical parava de trocar.
exec 9>"$CACHE/lock"
flock -n 9 || exit 0

while true; do
    # --follow: uma linha nova a cada mudança (música, play/pause...)
    # trackid = identificador da música | artUrl = capa do álbum
    playerctl -p spotify --follow metadata \
        --format '{{status}}|{{mpris:trackid}}|{{mpris:artUrl}}|{{title}}|{{artist}}|{{album}}' 2>/dev/null 9>&- |
    while IFS='|' read -r estado faixa url musica artista album; do
        if [ "$estado" != "$estado_anterior" ]; then       # play, pause ou fechou:
            "$SCRIPTS/wallpaper-pausa.sh" auto >/dev/null 2>&1 8>&- 9>&- &   # o vinil gira ou freia
            estado_anterior="$estado"
        fi
        [ -z "$url" ] && continue                          # Spotify fechou: fica o último
        if [ "$faixa" != "$faixa_anterior" ]; then         # trocou de MÚSICA
            # na primeira linha (ao iniciar) só baixa a capa, sem mostrar o cartão
            if [ -n "$faixa_anterior" ]; then
                troca_de_musica "$url" "$musica" "$artista" "$album" &
            else
                baixar_cartao "$url" &
            fi
            faixa_anterior="$faixa"
        fi
        [ -e "$DESLIGADO" ] && continue                    # tema musical desligado
        # já anotado E já aplicado: nada a fazer (se só foi anotado, por exemplo
        # porque a geração falhou, tenta de novo)
        [ "$url" = "$(cat "$PEDIDO" 2>/dev/null)" ] && [ "$url" = "$(cat "$ULTIMO" 2>/dev/null)" ] && continue
        echo "$url" > "$PEDIDO"                            # anota o mais recente...
        ajudante 9>&- &                                    # ...e acorda o ajudante
    done
    sleep 5   # o playerctl saiu (ex.: reinício do sistema de som): tenta de novo
done
