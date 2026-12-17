import Foundation

/// Média simples das medidas dos últimos `janela` segundos.
struct MediaMovel {
    let janela: TimeInterval
    private var medidas: [(data: Date, valor: Double)] = []

    init(janela: TimeInterval) { self.janela = janela }

    mutating func somar(_ valor: Double, em data: Date) {
        medidas.append((data, valor))
        podar(em: data)
    }

    /// Nil sem medida dentro da janela (por exemplo, logo depois de o Mac acordar).
    mutating func valor(em data: Date) -> Double? {
        podar(em: data)
        return medidas.isEmpty ? nil : medidas.reduce(0) { $0 + $1.valor } / Double(medidas.count)
    }

    mutating func limpar() { medidas.removeAll() }

    private mutating func podar(em data: Date) {
        let corte = data.addingTimeInterval(-janela)
        // `> data`: o relógio do Mac pode ter voltado.
        medidas.removeAll { $0.data < corte || $0.data > data }
    }
}

/// Potência que sai da bateria: média do último minuto da chave PPBR do SMC, lida a cada 2 s e só fora da tomada.
/// O AppleSmartBattery traz a corrente de um instante só, renovada a cada 60 s; e o PPBR instantâneo salta demais para
/// ler na barra. A referência para conferir é AccumulatedBatteryDischarge (PowerTelemetryData), que soma 1 medida por
/// segundo: em 6 min (2026-12-17) esta média ficou a cerca de 2% dela. Sem a chave, `watts` é nil e vale a corrente do AppleSmartBattery.
@MainActor
final class MedidorPotenciaBateria {
    static let janela: TimeInterval = 60
    static let intervalo: TimeInterval = 2

    private let smc = ConexaoSMC()
    private var media = MediaMovel(janela: janela)
    private var timer: Timer?

    /// Liga ao sair da tomada e desliga (esquecendo a média) ao voltar.
    func definirAtivo(_ ativo: Bool) {
        guard ativo != (timer != nil) else { return }
        guard ativo else {
            timer?.invalidate()
            timer = nil
            media.limpar()
            return
        }
        medir()
        let t = Timer(timeInterval: Self.intervalo, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.medir() }
        }
        t.tolerance = 1
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    /// Potência agora, sem média (diagnóstico).
    var instantanea: Double? { smc.ler("PPBR").flatMap { $0 > 0.05 && $0 < 300 ? $0 : nil } }

    var watts: Double? { media.valor(em: Date()) }

    private func medir() {
        if let w = instantanea { media.somar(w, em: Date()) }
    }
}
