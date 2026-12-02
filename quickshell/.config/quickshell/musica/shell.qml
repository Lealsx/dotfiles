// =============================================================
//  shell.qml — música na área de trabalho (Quickshell)
// =============================================================
//  Desenha por cima do papel de parede e ATRÁS das janelas:
//    - barras de som no rodapé (cava)
//    - nome da música, artista e progresso, ao lado do vinil
//    - o vinil entrando na capa (pausa) e saindo dela (play)
//  Para não pesar na placa de vídeo:
//    - só aparece no monitor cuja área de trabalho está vazia
//    - o cava só roda com música tocando e algo visível
//    - some no modo economia
//  Tema musical desligado (Super+Shift+W): ficam só as barras, cores Muzan.
//
//  Iniciar:  qs -c musica -d     Parar:  qs -c musica kill
//  Reler economia/tema:  qs -c musica ipc call musica atualizar
// =============================================================
import QtQuick
import Quickshell
import Quickshell.Io
import Quickshell.Wayland
import Quickshell.Hyprland
import Quickshell.Services.Mpris

ShellRoot {
    id: raiz

    // ---------- ajustes ----------
    readonly property int nBarras: 48        // igual ao "bars" do cava.conf
    readonly property int alturaBarras: 190  // altura máxima (px)
    readonly property int textoX: 1010       // onde começa o texto (o vinil acaba em 920)

    // ---------- estado ----------
    property var cores: ({ texto: "#f5ecee", apagado: "#b9a9ad", destaque: "#e3123b", destaque2: "#ff7b5c" })
    property var alturas: []
    property bool parado: true               // sem som: as barras descem suavemente
    property bool economia: true             // começa escondido até ler o estado
    property bool temaLigado: false

    // Vinil na capa: quem pede é o wallpaper-pausa.sh, depois que o vídeo parou
    property bool guardado: false
    property string pastaAlbum: ""           // pasta com fundo.png, vinil.png e frente.png
    property real angulo: 0                  // ângulo em que o disco parou no vídeo
    property real fora: 1                    // 1 = disco para fora, 0 = dentro da capa
    property real cobre: 0                   // 1 = desenho por cima do vídeo, 0 = escondido

    SequentialAnimation {
        id: entrar
        NumberAnimation { target: raiz; property: "cobre"; to: 1; duration: 120 }
        NumberAnimation { target: raiz; property: "fora"; to: 0; duration: 800; easing.type: Easing.InOutCubic }
    }
    SequentialAnimation {
        id: sair
        NumberAnimation { target: raiz; property: "fora"; to: 1; duration: 700; easing.type: Easing.OutCubic }
        NumberAnimation { target: raiz; property: "cobre"; to: 0; duration: 120 }
    }

    property int telasLivres: 0              // quantos monitores estão mostrando isto

    readonly property var spotify: Mpris.players.values.find(p => p.dbusName.includes("spotify")) ?? null
    readonly property bool tocandoAlgo: Mpris.players.values.some(p => p.isPlaying)

    function tempo(s) {
        s = Math.max(0, Math.floor(s))
        return Math.floor(s / 60) + ":" + String(s % 60).padStart(2, "0")
    }

    // Cores do álbum (geradas pelo matugen); relê quando o arquivo muda
    FileView {
        path: Quickshell.shellPath("cores.json")
        watchChanges: true
        onFileChanged: reload()
        onLoaded: { try { raiz.cores = JSON.parse(text()) } catch (e) { /* pego no meio da escrita */ } }
    }

    // Modo economia e tema musical (marcadores em ~/.cache)
    Process {
        id: estado
        running: true
        command: ["sh", "-c", "[ -e ~/.cache/hypr-economia ] && echo economia; [ -e ~/.cache/musica/desligado ] && echo desligado; echo fim"]
        stdout: StdioCollector {
            onStreamFinished: {
                raiz.economia = text.includes("economia")
                raiz.temaLigado = !text.includes("desligado")
            }
        }
    }
    IpcHandler {
        target: "musica"
        function atualizar(): void { estado.running = true }
        function guardar(angulo: real, pasta: string): void {
            raiz.angulo = angulo
            raiz.pastaAlbum = pasta
            if (raiz.guardado) return
            raiz.guardado = true
            sair.stop(); entrar.start()
        }
        // responde true se o disco estava na capa (quem pediu espera ele sair)
        function tirar(): bool {
            if (!raiz.guardado) return false
            raiz.guardado = false
            entrar.stop(); sair.start()
            return true
        }
    }
    // Ao iniciar, confere se a música está parada (o disco já começa na capa)
    Process { running: true; command: ["sh", "-c", "sleep 1; ~/.config/hypr/scripts/wallpaper-pausa.sh auto"] }

    // O som: uma linha por quadro, ex.: "0;120;830;..."
    Process {
        running: raiz.telasLivres > 0 && raiz.tocandoAlgo
        command: ["cava", "-p", Quickshell.shellPath("cava.conf")]
        stdout: SplitParser { onRead: linha => raiz.alturas = linha.split(";") }
        onRunningChanged: { raiz.parado = !running; if (!running) raiz.alturas = [] }
    }

    // ---------- uma janela por monitor ----------
    Variants {
        model: Quickshell.screens

        PanelWindow {
            id: janela
            required property var modelData
            screen: modelData

            readonly property var area: Hyprland.monitors.values.find(m => m.name === modelData.name)?.activeWorkspace ?? null
            readonly property bool livre: !raiz.economia && area !== null && area.toplevels.values.length === 0
            onLivreChanged: raiz.telasLivres += livre ? 1 : -1
            Component.onDestruction: if (livre) raiz.telasLivres -= 1

            visible: livre
            color: "transparent"
            anchors { top: true; bottom: true; left: true; right: true }
            exclusionMode: ExclusionMode.Ignore          // não reserva espaço
            WlrLayershell.layer: WlrLayer.Bottom         // acima do fundo, abaixo das janelas
            WlrLayershell.namespace: "musica-fundo"
            mask: Region {}                              // os cliques passam direto

            // Vinil entrando e saindo da capa: as mesmas peças do vídeo, na mesma
            // posição (DISCO, DISCO_CX, DISCO_CY e CAPA do musica-wallpaper.py)
            Item {
                anchors.fill: parent
                visible: raiz.temaLigado && raiz.cobre > 0
                opacity: raiz.cobre
                // o desenho é de 1920x1080; "cobre" a tela como o vídeo
                Item {
                    width: 1920; height: 1080
                    anchors.centerIn: parent
                    scale: Math.max(janela.width / 1920, janela.height / 1080)
                    readonly property string base: raiz.cobre > 0 ? "file://" + raiz.pastaAlbum : ""
                    Image { source: parent.base && parent.base + "/fundo.png" }
                    Image {
                        source: parent.base && parent.base + "/vinil.png"
                        x: 690 - 230 - 210 * (1 - raiz.fora)
                        y: 540 - 230
                        rotation: raiz.angulo
                        smooth: true
                    }
                    Image { source: parent.base && parent.base + "/frente.png" }
                }
            }

            // Barras de som
            Row {
                id: barras
                anchors { bottom: parent.bottom; horizontalCenter: parent.horizontalCenter }
                anchors.bottomMargin: 28
                height: raiz.alturaBarras
                spacing: 12
                readonly property real larg: (janela.width - 160 - spacing * (raiz.nBarras - 1)) / raiz.nBarras

                Repeater {
                    model: raiz.nBarras
                    Rectangle {
                        required property int index
                        // 0 no meio da tela, 1 nas pontas
                        readonly property real ponta: Math.abs(index - (raiz.nBarras - 1) / 2) / (raiz.nBarras / 2)
                        anchors.bottom: parent.bottom
                        width: barras.larg
                        height: Math.max(6, (Number(raiz.alturas[index]) || 0) / 1000 * raiz.alturaBarras)
                        radius: Math.min(width, height) / 2
                        opacity: raiz.parado ? 0.35 : 0.9
                        // só ao parar: com música, o cava já manda o movimento pronto
                        Behavior on height { enabled: raiz.parado; NumberAnimation { duration: 900; easing.type: Easing.OutCubic } }
                        Behavior on opacity { NumberAnimation { duration: 900 } }
                        gradient: Gradient {
                            GradientStop { position: 0; color: raiz.cores.destaque }
                            GradientStop { position: 1; color: Qt.alpha(raiz.cores.destaque2, 0.35 + 0.35 * (1 - ponta)) }
                        }
                    }
                }
            }

            // Nome da música e progresso
            Column {
                visible: raiz.temaLigado && raiz.spotify !== null && raiz.spotify.trackTitle !== ""
                x: raiz.textoX
                anchors.verticalCenter: parent.verticalCenter
                width: janela.width - raiz.textoX - 120
                spacing: 14

                Text {
                    width: parent.width
                    text: raiz.spotify?.trackTitle ?? ""
                    textFormat: Text.PlainText
                    color: raiz.cores.texto
                    font { family: "Adwaita Sans"; pixelSize: 58; weight: Font.Bold; letterSpacing: -1 }
                    wrapMode: Text.Wrap
                    maximumLineCount: 2
                    elide: Text.ElideRight
                    lineHeight: 0.95
                }
                Text {
                    width: parent.width
                    text: [raiz.spotify?.trackArtist, raiz.spotify?.trackAlbum].filter(t => t).join("  ·  ")
                    textFormat: Text.PlainText
                    color: raiz.cores.apagado
                    font { family: "Adwaita Sans"; pixelSize: 24 }
                    elide: Text.ElideRight
                }
                Item { width: 1; height: 10 }
                Rectangle {
                    id: trilho
                    width: parent.width
                    height: 4
                    radius: 2
                    color: Qt.alpha(raiz.cores.texto, 0.2)
                    readonly property real total: raiz.spotify?.length ?? 0
                    readonly property real feito: total > 0 ? Math.min(1, raiz.spotify.position / total) : 0
                    Rectangle {
                        width: parent.width * parent.feito
                        height: parent.height
                        radius: 2
                        color: raiz.cores.destaque
                    }
                    Rectangle {
                        x: parent.width * parent.feito - width / 2
                        anchors.verticalCenter: parent.verticalCenter
                        width: 12; height: 12; radius: 6
                        color: raiz.cores.destaque
                    }
                }
                Item {
                    width: parent.width
                    height: 20
                    Text {
                        text: raiz.tempo(raiz.spotify?.position ?? 0)
                        color: raiz.cores.apagado
                        font { family: "Adwaita Sans"; pixelSize: 16 }
                    }
                    Text {
                        anchors.right: parent.right
                        text: raiz.tempo(trilho.total)
                        color: raiz.cores.apagado
                        font { family: "Adwaita Sans"; pixelSize: 16 }
                    }
                }
            }
        }
    }

    // A posição não avisa sozinha que mudou: pede 1x por segundo
    Timer {
        interval: 1000
        repeat: true
        running: raiz.telasLivres > 0 && raiz.temaLigado && (raiz.spotify?.isPlaying ?? false)
        onTriggered: raiz.spotify.positionChanged()
    }
}
