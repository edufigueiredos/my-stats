import SwiftUI
import AppKit
import Observation

@main
enum Entrada {
    /// Trava de arquivo mantida aberta enquanto o app roda: uma segunda cópia (instalador e item de login abrindo
    /// juntos, por exemplo) não consegue a trava e sai, sem duplicar os ícones. Builds de desenvolvimento ficam de fora.
    nonisolated(unsafe) private static var trava: Int32 = -1

    private static func unicaCopia() -> Bool {
        if Bundle.main.executablePath?.contains("/.build/") == true { return true }
        let caminho = NSTemporaryDirectory() + "ConsumoBateria.trava"
        let fd = open(caminho, O_CREAT | O_RDWR, 0o600)
        guard fd >= 0 else { return true }
        if flock(fd, LOCK_EX | LOCK_NB) != 0 {
            close(fd)
            return false
        }
        trava = fd
        return true
    }

    @MainActor
    static func main() {
        let args = CommandLine.arguments
        if let i = args.firstIndex(of: "--foto"), i + 1 < args.count {
            Foto.gerar(pasta: args[i + 1])
            return
        }
        if args.contains("--sensores") {
            // Diagnóstico: lê os sensores duas vezes, imprime e sai.
            let leitor = LeitorSensores()
            var r: LeituraSensores?
            var tempos: [Double] = []
            for _ in 0..<2 {
                let inicio = Date()
                r = leitor.ler(entradaSistemaW: nil, carregadorW: nil)
                tempos.append(Date().timeIntervalSince(inicio) * 1000)
            }
            func t(_ v: Double?) -> String { v.map { String(format: "%.1f °C", $0) } ?? "—" }
            print("CPU \(t(r?.cpuC)) · GPU \(t(r?.gpuC)) · SSD \(t(r?.ssdC)) · Bateria \(t(r?.bateriaC))")
            for v in r?.ventoinhas ?? [] {
                print("\(v.nome): \(Formato.rpm(v.rpm)) · \(v.fracao.map { Formato.percentual($0 * 100) } ?? "—") (mín. \(v.minimoRpm.map(Formato.rpm) ?? "—"), máx. \(v.maximoRpm.map(Formato.rpm) ?? "—"))")
            }
            if args.contains("--todas") {
                print("Sensores HID: " + (r?.todas ?? []).map { String(format: "%@ %.1f", $0.nome, $0.valorC) }.joined(separator: " · "))
                print("SMC T…: " + leitor.chavesSMC(prefixo: "T").map { String(format: "%@ %.1f", $0.chave, $0.watts) }.joined(separator: " · "))
            }
            for (nome, prefixo) in [("Potências", "P"), ("Ventoinhas", "F")] {
                print("\(nome) do SMC: " + leitor.chavesSMC(prefixo: prefixo).map { String(format: "%@ %.1f", $0.chave, $0.watts) }
                    .joined(separator: " · "))
            }
            let soc = LeitorEnergiaSoC()
            for _ in 0..<3 {
                RunLoop.main.run(until: Date().addingTimeInterval(2))
                let e = soc.ler()
                print(String(format: "GPU ligada %.0f%% · %.0f MHz (máx. %.0f) · %.1f W",
                             e?.gpuAtivo ?? -1, e?.gpuMHz ?? -1, e?.gpuMaxMHz ?? -1, e?.gpuW ?? -1))
            }
            print(String(format: "1ª leitura %.0f ms, 2ª %.0f ms", tempos[0], tempos[1]))
            return
        }
        if let i = args.firstIndex(of: "--potencia") {
            // Diagnóstico: compara por N segundos (padrão 60) a média do app com o sensor e o AppleSmartBattery.
            let total = i + 1 < args.count ? Double(args[i + 1]) ?? 60 : 60
            let medidor = MedidorPotenciaBateria()
            medidor.definirAtivo(true)
            let inicio = Date()
            print("segundo;sensor_W;media_1min_W;smartbattery_W;carga_mAh")
            repeat {
                RunLoop.main.run(until: Date().addingTimeInterval(5))
                let l = LeitorBateria.ler()
                func n(_ v: Double?) -> String { v.map { String(format: "%.1f", $0) } ?? "-" }
                print("\(Int(Date().timeIntervalSince(inicio)));\(n(medidor.instantanea));\(n(medidor.watts));\(n(l.map { abs($0.watts) }));\(l?.cargaMah ?? 0)")
                fflush(stdout)
            } while Date().timeIntervalSince(inicio) < total
            return
        }
        guard Entrada.unicaCopia() else { return }
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let delegado = AppDelegate(ligarTodosOsModulos: args.contains("--ligar-modulos"))
        app.delegate = delegado
        app.run()
    }
}

/// Painel que lê o Monitor (@Observable) no próprio corpo, para atualizar ao vivo enquanto está aberto.
private struct PainelAoVivo: View {
    let monitor: Monitor
    let acoes: AcoesPainel

    var body: some View {
        PainelBateria(situacao: monitor.situacao, ajustes: .compartilhado, acoes: acoes,
                      alturaMaxima: TelaDoClique.compartilhada.alturaVisivel)
    }
}

private struct DetalhesAoVivo: View {
    let monitor: Monitor

    var body: some View {
        JanelaDetalhes(historico: monitor.historico, situacao: monitor.situacao)
    }
}

private struct PreferenciasAoVivo: View {
    let monitor: Monitor
    let monitorModulos: MonitorModulos
    let ajustesModulos: AjustesModulos
    let navegacao: NavegacaoPreferencias

    var body: some View {
        // Módulo desligado não é lido; a prévia do editor usa os dados de exemplo onde falta leitura.
        let leituras = monitorModulos.leituras.completando(com: .exemplo)
        let exemplo = monitorModulos.series.series.isEmpty
        let series = exemplo ? SeriesModulos.exemplo(agora: leituras.data) : monitorModulos.series
        PreferenciasComMenu(ajustes: .compartilhado, ajustesModulos: ajustesModulos, navegacao: navegacao,
                            leituras: leituras, series: series, situacao: monitor.situacao,
                            abrirAoIniciar: monitor.abrirAoIniciar,
                            alternarAbrirAoIniciar: { monitor.alternarAbrirAoIniciar($0) })
    }
}

private extension LeiturasModulos {
    /// Mantém o que foi lido e completa o resto com `outro` (prévia das Preferências).
    func completando(com outro: LeiturasModulos) -> LeiturasModulos {
        var l = self
        l.cpu = cpu ?? outro.cpu
        l.gpu = gpu ?? outro.gpu
        l.memoria = memoria ?? outro.memoria
        l.disco = disco ?? outro.disco
        l.rede = rede ?? outro.rede
        l.sensores = sensores ?? outro.sensores
        l.energia = energia ?? outro.energia
        if l.ligadoDesde == nil { l.ligadoDesde = outro.ligadoDesde }
        return l
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var monitor: Monitor?
    private var monitorModulos: MonitorModulos?
    private var barra: ControladorBarra?
    private var barraModulos: ControladorModulos?
    private let ajustesModulos: AjustesModulos
    private let navegacaoPreferencias = NavegacaoPreferencias()
    private var atualizador: Atualizador?

    /// `ligarTodosOsModulos` (--ligar-modulos): para conferir a barra sem mexer no UserDefaults do dono.
    init(ligarTodosOsModulos: Bool = false) {
        if ligarTodosOsModulos {
            let a = AjustesModulos(persistir: false)
            for m in Modulo.allCases { a.alternar(m, ligado: true) }
            ajustesModulos = a
        } else {
            ajustesModulos = .compartilhado
        }
        super.init()
    }
    private var janelaDetalhes: NSWindow?
    private var janelaPreferencias: NSWindow?

    func applicationDidFinishLaunching(_ notificacao: Notification) {
        let monitor = Monitor()
        self.monitor = monitor
        var acoes = AcoesPainel(
            maisInformacoes: { [weak self] in self?.abrirDetalhes() },
            preferencias: { [weak self] in self?.abrirPreferencias() },
            sair: { NSApp.terminate(nil) })
        acoes.recarregar = { monitor.atualizar() }
        barra = ControladorBarra(
            conteudoPainel: { AnyView(RaizTematica { PainelAoVivo(monitor: monitor, acoes: acoes) }) },
            abrirDetalhes: { [weak self] in self?.abrirDetalhes() },
            abrirPreferencias: { [weak self] in self?.abrirPreferencias(pagina: .bateria) },
            pegarSituacao: { monitor.situacao },
            abrirPreferenciasModulos: { [weak self] in self?.abrirPreferencias(pagina: .modulo(.cpu)) },
            ajustesModulos: ajustesModulos)
        let atualizador = Atualizador()
        self.atualizador = atualizador
        barra?.atualizador = atualizador
        observar()

        // Os módulos nascem depois da bateria, para o item dela ficar na ponta direita.
        let modulos = MonitorModulos(ajustes: ajustesModulos) {
            let bateria = monitor.atual.flatMap { $0.naTomada ? nil : abs($0.watts) }
            return (monitor.detalhes.entradaSistemaW, monitor.detalhes.adaptadorW, bateria)
        }
        monitorModulos = modulos
        barraModulos = ControladorModulos(
            monitor: modulos, ajustes: ajustesModulos,
            pegarSituacao: { monitor.situacao },
            abrirPreferencias: { [weak self] pagina in self?.abrirPreferencias(pagina: pagina) },
            abrirBateria: { [weak self] in
                // Dá tempo de o popover dos módulos fechar antes de abrir o da bateria.
                Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(200))
                    self?.barra?.abrirPopover()
                }
            })
        barra?.definirVisivel(ajustesModulos.bateriaNaBarra)
        observarModulos()
        ControleVentoinhas.compartilhado.iniciar()
    }

    func applicationWillTerminate(_ notificacao: Notification) {
        monitor?.salvar()
        monitorModulos?.gravarRedeAgora()
        ControleVentoinhas.compartilhado.encerrar()
    }

    /// Mesma ideia de `observar()`, para os módulos: leitura, séries e ajustes que mudam a barra.
    private func observarModulos() {
        guard let monitorModulos else { return }
        let a = ajustesModulos
        withObservationTracking {
            _ = monitorModulos.leituras
            _ = monitorModulos.series
            _ = a.modulos
            _ = a.modoBarra
            _ = a.intervalo
            _ = a.bateriaNaBarra
        } onChange: { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                self.barraModulos?.reconstruirSeNecessario()
                self.barraModulos?.redesenhar()
                self.monitorModulos?.reavaliar()
                self.barra?.definirVisivel(self.ajustesModulos.bateriaNaBarra)
                self.observarModulos()
            }
        }
    }

    /// Redesenha o item da barra quando a leitura ou um ajuste que o afeta muda; o rastreio vale uma
    /// mudança só, então é registrado de novo a cada vez.
    private func observar() {
        guard let monitor else { return }
        withObservationTracking {
            let a = Ajustes.compartilhado
            _ = monitor.atual
            _ = monitor.detalhes
            _ = a.formatoBarra
            _ = a.configs
            _ = a.colorirBarra
            _ = a.casasDecimais
            _ = a.sentido
            _ = a.mediaRitmo
            _ = a.limiteAlto
            _ = a.estadoEmPrevia
            _ = a.formatosSalvos
        } onChange: { [weak self] in
            Task { @MainActor in
                self?.barra?.redesenhar()
                self?.observar()
            }
        }
    }

    // MARK: Janelas

    private func abrirDetalhes() {
        guard let monitor else { return }
        mostrar(&janelaDetalhes, titulo: "Mais informações", tamanho: NSSize(width: 1240, height: 860),
                minimo: NSSize(width: 1000, height: 700)) {
            AnyView(RaizTematica { DetalhesAoVivo(monitor: monitor) })
        }
    }

    private func abrirPreferencias(pagina: PaginaPreferencias = .bateria) {
        guard let monitor, let monitorModulos else { return }
        navegacaoPreferencias.pagina = pagina
        let ajustesModulos = self.ajustesModulos
        let navegacao = navegacaoPreferencias
        mostrar(&janelaPreferencias, titulo: "Preferências", tamanho: NSSize(width: 1040, height: 780),
                minimo: NSSize(width: 860, height: 560)) {
            AnyView(RaizTematica {
                PreferenciasAoVivo(monitor: monitor, monitorModulos: monitorModulos,
                                   ajustesModulos: ajustesModulos, navegacao: navegacao)
            })
        }
    }

    private func mostrar(_ janela: inout NSWindow?, titulo: String, tamanho: NSSize, minimo: NSSize,
                         conteudo: () -> AnyView) {
        if janela == nil {
            let w = NSWindow(contentViewController: NSHostingController(rootView: conteudo()))
            w.title = titulo
            w.styleMask = [.titled, .closable, .miniaturizable, .resizable]
            w.isReleasedWhenClosed = false
            let visivel = NSScreen.main?.visibleFrame.size ?? tamanho
            w.setContentSize(NSSize(width: min(tamanho.width, visivel.width - 40),
                                    height: min(tamanho.height, visivel.height - 40)))
            w.contentMinSize = NSSize(width: min(minimo.width, visivel.width - 40),
                                      height: min(minimo.height, visivel.height - 40))
            w.center()
            if janela == nil, titulo == "Preferências" {
                // Fechar a janela é só um orderOut: o onDisappear pode não disparar, então zera a prévia aqui.
                NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: w, queue: .main) { _ in
                    MainActor.assumeIsolated { Ajustes.compartilhado.estadoEmPrevia = nil }
                }
            }
            janela = w
        }
        NSApp.activate()
        janela?.makeKeyAndOrderFront(nil)
    }
}
