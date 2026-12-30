// Barra lateral para Napkin Canvas. En la raíz (~/Napkin si no se elige otra), una carpeta con diseños .html es un
// canvas suelto; cualquier otra es una sección y cada subcarpeta suya un canvas. Los nombres visibles se guardan en .nombres.json: renombrar no mueve archivos.
import AppKit
import Carbon.HIToolbox
import CryptoKit
import SwiftUI
import UniformTypeIdentifiers

let raiz: URL = {
    // Otra carpeta: defaults write local.napkin.disenos carpeta /ruta/completa
    if let c = UserDefaults.standard.string(forKey: "carpeta"), !c.isEmpty {
        return URL(fileURLWithPath: (c as NSString).expandingTildeInPath)
    }
    return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Napkin")
}()
let napkinApp = URL(fileURLWithPath: "/Applications/Napkin Canvas.app")
let napkinBin = napkinApp.appendingPathComponent("Contents/MacOS/napkin")
let ancho: CGFloat = 276
let margen: CGFloat = 16          // el de los controles de Napkin; adentro entra la sombra
let altoPestanas: CGFloat = 40   // las pestañas de Napkin
let altoControles: CGFloat = 56  // sus controles de arriba a la izquierda (Find, edición), con margen

/// Los colores del tema oscuro de Napkin (pkg/render/theme.blood), para que la barra se lea como parte de la app.
enum Tono {
    static func hex(_ h: UInt32) -> Color { Color(.sRGB, red: Double(h >> 16 & 255) / 255, green: Double(h >> 8 & 255) / 255, blue: Double(h & 255) / 255) }
    static let hundido = hex(0x151618), elevado = hex(0x36383e), panel = hex(0x2b2d31), borde = hex(0x3f4148)
    static let texto = Color.white, apagado = hex(0xa1a6b0), elegido = hex(0x45474f), claro = hex(0xd3d6dc), foco = hex(0x60a5fa)
    static let sobre = Color.white.opacity(0.07), apretado = Color.white.opacity(0.12)
}
/// Los tiempos del movimiento. Salir es más rápido que entrar; con Reducir movimiento quedan solo los fundidos.
enum Ritmo {
    static var reducido: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
    static func curva(_ s: Double) -> Animation { .timingCurve(0.23, 1, 0.32, 1, duration: s) }
    static let toque = curva(0.12), lista = curva(0.18), entrada = curva(0.28), asiento = curva(0.42), salida = 0.15
}

struct Canvas: Identifiable, Equatable { let id: String; let url: URL; var nombre: String; var disenos = 0; var portada: URL? }
struct Seccion: Identifiable, Equatable {
    let id: String; var nombre: String; var canvases: [Canvas]
    /// El grupo de los canvas sueltos no es una carpeta: no se renombra, no se borra ni se crea nada en él.
    var esSueltos: Bool { id.isEmpty }
}
struct Diseno: Identifiable { let id: URL; let titulo: String }

final class Modelo: ObservableObject {
    @Published var secciones: [Seccion] = []
    @Published var activo = ""
    @Published var editando: String?
    @Published var borrador = ""
    @Published var plegada = false
    @Published var corrida = false   // la barra abierta, fuera de su lugar: entrando o saliendo
    var encima = false               // la barra tapa el tablero porque no hay lugar al lado
    var acomodar: () -> Void = {}    // la ventana toma el tamaño que pide `plegada`
    @Published var aviso: String?
    @Published var exportando = false
    @Published var cerradas = Set(UserDefaults.standard.stringArray(forKey: "cerradas") ?? []) {
        didSet { UserDefaults.standard.set(Array(cerradas), forKey: "cerradas") }
    }
    /// Los canvas que muestran la lista de sus diseños.
    @Published var desplegados = Set(UserDefaults.standard.stringArray(forKey: "desplegados") ?? []) {
        didSet { UserDefaults.standard.set(Array(desplegados), forKey: "desplegados") }
    }
    @Published var minis: [String: NSImage] = [:]
    private var hechas: [String: Date] = [:]          // de qué versión del diseño es cada miniatura
    private var titulos: [URL: (Date, String)] = [:]
    private let taller = DispatchQueue(label: "miniaturas", qos: .utility)
    private var reciente: String?
    private var pedidoIr = 0
    private var abriendo: (ruta: String, hasta: Date)?
    private var nombresRotos = false
    private(set) var pendiente: String?   // borrado que espera a que se cierre su pestaña
    private var nombres: [String: String] = [:]
    private let archivo = raiz.appendingPathComponent(".nombres.json")

    func carpetas(_ u: URL) -> [URL] {
        let c = (try? FileManager.default.contentsOfDirectory(at: u, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles])) ?? []
        return c.filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
    }
    func recargar() {
        if editando != nil { return }
        if let d = try? Data(contentsOf: archivo) {
            if let n = try? JSONDecoder().decode([String: String].self, from: d) { nombres = n; nombresRotos = false }
            else if !nombresRotos { nombresRotos = true; aviso = "El archivo .nombres.json tiene un error. No se guardan nombres hasta corregirlo." }
        }
        let todas = carpetas(raiz), sueltos = todas.filter(esCanvas)
        var nuevas = todas.filter { !sueltos.contains($0) }.map { s in
            let ids = s.lastPathComponent
            return Seccion(id: ids, nombre: nombres[ids] ?? ids, canvases: carpetas(s).map { c in
                let id = ids + "/" + c.lastPathComponent
                return canvas(id, c)
            })
        }
        if !sueltos.isEmpty {
            nuevas.append(Seccion(id: "", nombre: "Sin sección", canvases: sueltos.map { canvas($0.lastPathComponent, $0) }))
        }
        if nuevas != secciones { secciones = nuevas }
        for c in secciones.flatMap(\.canvases) { retratar(c) }
    }
    private func canvas(_ id: String, _ u: URL) -> Canvas {
        let l = archivosDiseno(u)
        return Canvas(id: id, url: u, nombre: nombres[id] ?? u.lastPathComponent, disenos: l.count, portada: l.first)
    }
    func fecha(_ u: URL) -> Date? { (try? FileManager.default.attributesOfItem(atPath: u.path))?[.modificationDate] as? Date }
    /// La miniatura del primer diseño, hecha con `napkin shot` y guardada en Cachés. Se rehace si cambia el diseño o un .css de su carpeta.
    private func retratar(_ c: Canvas) {
        guard let p = c.portada else { minis[c.id] = nil; hechas[c.id] = nil; return }
        let css = ((try? FileManager.default.contentsOfDirectory(at: c.url, includingPropertiesForKeys: nil)) ?? []).filter { $0.pathExtension == "css" }
        guard let f = ([p] + css).compactMap(fecha).max(), hechas[c.id] != f else { return }
        hechas[c.id] = f
        let clave = SHA256.hash(data: Data("\(p.path)|\(f.timeIntervalSince1970)".utf8)).prefix(12).map { String(format: "%02x", $0) }.joined()
        let dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("local.napkin.disenos")
        let png = dir.appendingPathComponent(clave + ".png")
        taller.async {
            if !FileManager.default.fileExists(atPath: png.path) {
                try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                let x = Process(); x.executableURL = napkinBin
                x.arguments = ["shot", p.path, "-o", png.path, "--scale", "0.12"]
                x.standardOutput = FileHandle.nullDevice; x.standardError = FileHandle.nullDevice
                guard (try? x.run()) != nil else { return }
                x.waitUntilExit()
            }
            guard let i = NSImage(contentsOf: png) else { return }
            DispatchQueue.main.async { if self.hechas[c.id] == f { withAnimation(Ritmo.lista) { self.minis[c.id] = i } } }
        }
    }
    /// Una carpeta de la raíz con diseños adentro es un canvas; sus subcarpetas son recursos (img, fonts), no canvas.
    func esCanvas(_ u: URL) -> Bool { !archivosDiseno(u).isEmpty }
    /// El nombre, o el nombre con un número si otra carpeta del mismo lugar ya se ve así.
    func libre(_ t: String, para id: String) -> String {
        let propia = raiz.appendingPathComponent(id), padre = (id as NSString).deletingLastPathComponent
        let usados = carpetas(propia.deletingLastPathComponent()).map(\.lastPathComponent)
            .filter { $0 != propia.lastPathComponent }
            .map { nombres[padre.isEmpty ? $0 : padre + "/" + $0] ?? $0 }
        var n = t, i = 2
        while usados.contains(where: { $0.localizedCaseInsensitiveCompare(n) == .orderedSame }) { n = "\(t) \(i)"; i += 1 }
        return n
    }
    func empezar(_ id: String, _ nombre: String) {
        var id = id
        if editando != nil && editando != id { id = vigente(id, guardar()) }
        borrador = nombre; editando = id
    }
    func cancelar() { editando = nil; reciente = nil; recargar() }
    /// Si al guardar se movió una carpeta, el id que tenía la vista quedó viejo.
    func vigente(_ id: String, _ mov: (de: String, a: String)?) -> String {
        guard let mov else { return id }
        return id == mov.de ? mov.a : id.hasPrefix(mov.de + "/") ? mov.a + id.dropFirst(mov.de.count) : id
    }
    private var cierre: DispatchWorkItem?   // la barra está saliendo; se puede arrepentir
    func alternarBarra() { if plegada || cierre != nil { desplegar() } else { plegar() } }
    func plegar() {
        guard !plegada, cierre == nil else { return }
        guardar()
        withAnimation(Ritmo.curva(Ritmo.salida)) { corrida = true }
        // Un reloj y no el fin de la animación: si la ventana se esconde a mitad de camino, igual termina plegada.
        let c = DispatchWorkItem { self.cierre = nil; self.plegada = true; self.corrida = false; self.acomodar() }
        cierre = c; DispatchQueue.main.asyncAfter(deadline: .now() + Ritmo.salida, execute: c)
    }
    func desplegar() {
        if let c = cierre { c.cancel(); cierre = nil; return entrar() }   // vuelve desde donde estaba
        guard plegada else { return }
        corrida = true; plegada = false; acomodar()
        DispatchQueue.main.async { self.entrar() }
    }
    func entrar() { if cierre == nil { withAnimation(Ritmo.entrada) { corrida = false } } }
    func alternar(_ id: String) { if cerradas.remove(id) == nil { cerradas.insert(id) } }
    func desglosar(_ id: String) { if desplegados.remove(id) == nil { desplegados.insert(id) } }
    func escribirNombres() {
        if nombresRotos { return }
        let e = JSONEncoder(); e.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        do { try e.encode(nombres).write(to: archivo, options: .atomic) } catch { aviso = "No se pudo guardar el nombre" }
    }
    @discardableResult func guardar() -> (de: String, a: String)? {
        guard let id = editando else { return nil }
        editando = nil
        let nueva = reciente == id; reciente = nil
        var mov: (de: String, a: String)?
        let escrito = borrador.trimmingCharacters(in: .whitespacesAndNewlines)
        let t = escrito.isEmpty ? "" : libre(escrito, para: id)
        let viejo = raiz.appendingPathComponent(id)
        if !t.isEmpty {
            // Solo si es nueva y sigue vacía (sin abrir) la carpeta toma el nombre; así la pestaña de Napkin también.
            let vacia = (try? FileManager.default.contentsOfDirectory(atPath: viejo.path))?.isEmpty == true
            let sirve = !t.hasPrefix(".") && !t.contains("/") && !t.contains(":")
            let destino = viejo.deletingLastPathComponent().appendingPathComponent(sirve ? t : "x")
            if t == viejo.lastPathComponent { nombres[id] = nil }
            else if nueva && vacia && sirve && !FileManager.default.fileExists(atPath: destino.path),
                    (try? FileManager.default.moveItem(at: viejo, to: destino)) != nil {
                let padre = (id as NSString).deletingLastPathComponent
                let nuevo = padre.isEmpty ? t : padre + "/" + t
                nombres = nombres.filter { k, _ in ![id, nuevo].contains { k == $0 || k.hasPrefix($0 + "/") } }
                mov = (id, nuevo)
            } else { nombres[id] = t }
            escribirNombres()
        }
        recargar()
        return mov
    }
    func nueva(en seccion: String?) {
        let sec = seccion.map { vigente($0, guardar()) }
        if sec == nil { guardar() }
        if let sec { cerradas.remove(sec) }
        let padre = sec.map { raiz.appendingPathComponent($0) } ?? raiz
        let base = sec == nil ? "Nueva sección" : "Nuevo canvas"
        var n = base, i = 2
        while FileManager.default.fileExists(atPath: padre.appendingPathComponent(n).path) { n = "\(base) \(i)"; i += 1 }
        do { try FileManager.default.createDirectory(at: padre.appendingPathComponent(n), withIntermediateDirectories: false) }
        catch { aviso = "No se pudo crear la carpeta"; return }
        let id = sec.map { $0 + "/" + n } ?? n
        nombres = nombres.filter { $0.key != id && !$0.key.hasPrefix(id + "/") }; escribirNombres()
        recargar(); empezar(id, n); reciente = id
    }
    func archivosDiseno(_ u: URL) -> [URL] {
        let c = (try? FileManager.default.contentsOfDirectory(at: u, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? []
        return c.filter { ["html", "htm"].contains($0.pathExtension.lowercased()) }
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
    }
    func disenos(_ u: URL) -> [Diseno] {
        archivosDiseno(u).map { f in
            let cuando = fecha(f) ?? .distantPast
            if let (d, t) = titulos[f], d == cuando { return Diseno(id: f, titulo: t) }
            var t = f.deletingPathExtension().lastPathComponent
            if let h = try? String(contentsOf: f, encoding: .utf8), let x = h.range(of: "<title>", options: .caseInsensitive),
               let y = h.range(of: "</title>", options: .caseInsensitive, range: x.upperBound..<h.endIndex) {
                let v = h[x.upperBound..<y.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "&amp;", with: "&")
                if !v.isEmpty { t = v }
            }
            titulos[f] = (cuando, t)
            return Diseno(id: f, titulo: t)
        }
    }

    var canvasActivo: Canvas? { secciones.flatMap(\.canvases).first { $0.url.path == activo } }

    // Borrar: siempre a la Papelera, nunca definitivo.
    /// Se mira el disco al preguntar, y solo se dice que algo está vacío si no tiene ningún archivo a la vista.
    func textoBorrado(id: String, nombre: String) -> (titulo: String, detalle: String) {
        let u = raiz.appendingPathComponent(id), d = archivosDiseno(u).count, recuperar = "a la Papelera y lo puedes recuperar desde ahí."
        let visibles = try? FileManager.default.contentsOfDirectory(at: u, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])
        let vacia = visibles?.isEmpty == true
        if id.contains("/") || d > 0 {
            return ("¿Borrar el canvas «\(nombre)»?", vacia ? "Está vacío. Va a la Papelera."
                : d == 0 ? "No tiene diseños, pero sí otros archivos. Va \(recuperar)" : "Tiene \(d) \(d == 1 ? "diseño" : "diseños"). Va \(recuperar)")
        }
        let n = carpetas(u).count
        return ("¿Borrar la sección «\(nombre)»?", vacia ? "Está vacía. Va a la Papelera."
            : n == 0 ? "No tiene canvas, pero sí otros archivos. Todo va \(recuperar)" : "Tiene \(n) canvas, que se borran con ella. Todo va \(recuperar)")
    }
    func confirmarBorrado(id: String, nombre: String) {
        let id = vigente(id, guardar())
        let a = NSAlert(); a.alertStyle = .warning
        (a.messageText, a.informativeText) = textoBorrado(id: id, nombre: nombre)
        a.addButton(withTitle: "Borrar").hasDestructiveAction = true
        a.addButton(withTitle: "Cancelar").keyEquivalent = "\u{1b}"
        a.window.level = .modalPanel
        NSApp.activate(ignoringOtherApps: true)
        guard a.runModal() == .alertFirstButtonReturn else { return }
        // Con la pestaña abierta, Napkin volvería a crear la carpeta al guardar: se espera a que se cierre.
        consultarAbiertos { rutas in
            guard let rutas else { self.aviso = "Napkin no responde. Prueba borrar de nuevo."; return }
            if self.abierto(id, rutas) { self.pendiente = id; self.aviso = "Cierra la pestaña de «\(nombre)» en Napkin (⌘W) y se borra sola." }
            else { self.borrar(id) }
        }
    }
    func abierto(_ id: String, _ rutas: [String]) -> Bool {
        let u = raiz.appendingPathComponent(id).path
        return rutas.contains { $0 == u || $0.hasPrefix(u + "/") }
    }
    func cerrarAviso() { aviso = nil; pendiente = nil }
    func revisarPendiente(_ rutas: [String]) {
        guard let id = pendiente, editando == nil, !abierto(id, rutas) else { return }
        pendiente = nil; aviso = nil; borrar(id)
    }
    func borrar(_ id: String) {
        let u = raiz.appendingPathComponent(id)
        guard !id.isEmpty, secciones.contains(where: { $0.id == id || $0.canvases.contains { $0.id == id } }) else { return }
        do { try FileManager.default.trashItem(at: u, resultingItemURL: nil) }
        catch { aviso = "No se pudo borrar"; return }
        nombres = nombres.filter { $0.key != id && !$0.key.hasPrefix(id + "/") }
        escribirNombres(); cerradas.remove(id); desplegados = desplegados.filter { $0 != id && !$0.hasPrefix(id + "/") }; withAnimation(Ritmo.lista) { recargar() }
    }

    // Compartir
    func elegirPDF(_ archivos: [URL], nombre: String) {
        let p = NSSavePanel(); p.allowedContentTypes = [.pdf]; p.level = .modalPanel
        p.nameFieldStringValue = nombre.replacingOccurrences(of: "/", with: "-") + ".pdf"
        p.directoryURL = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
        NSApp.activate(ignoringOtherApps: true)
        guard p.runModal() == .OK, let d = p.url else { return }
        exportar(archivos, a: d) { ok in if ok { NSWorkspace.shared.activateFileViewerSelecting([d]) } }
    }
    func exportar(_ archivos: [URL], a destino: URL, fin: @escaping (Bool) -> Void) {
        exportando = true; aviso = nil
        let p = Process(); p.executableURL = napkinBin
        p.arguments = ["pdf"] + archivos.map(\.path) + ["-o", destino.path, "--compression", "share"]
        p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
        p.terminationHandler = { q in DispatchQueue.main.async {
            self.exportando = false; let ok = q.terminationStatus == 0
            if !ok { self.aviso = "No se pudo exportar el PDF" }
            fin(ok)
        } }
        do { try p.run() } catch { exportando = false; aviso = "No se encontró Napkin Canvas"; fin(false) }
    }
    func verEnNavegador(_ f: URL) {
        // El navegador predeterminado, aunque los .html estén asociados a un editor.
        guard let nav = NSWorkspace.shared.urlForApplication(toOpen: URL(string: "https://example.com")!) else { aviso = "No hay navegador"; return }
        NSWorkspace.shared.open([f], withApplicationAt: nav, configuration: NSWorkspace.OpenConfiguration())
    }
    func abrir(_ c: Canvas) {
        // Se marca ya, sin esperar a que Napkin conteste que lo trajo al frente.
        activo = c.url.path; abriendo = (c.url.path, Date().addingTimeInterval(2))
        let conf = NSWorkspace.OpenConfiguration()
        conf.environment = ["NAPKIN_NO_UPDATE_CHECK": "1"]
        NSWorkspace.shared.open([c.url], withApplicationAt: napkinApp, configuration: conf) { _, e in
            DispatchQueue.main.async {
                self.aviso = e == nil ? nil : "No se pudo abrir el canvas"
                if e != nil { self.abriendo = nil }
            }
        }
    }
    /// Abre el canvas y lleva la vista de Napkin al diseño. Recién abierto, el tablero tarda un momento en tener
    /// sus tarjetas, así que se insiste hasta que conteste. Otro clic lo reemplaza.
    func ir(a d: Diseno, en c: Canvas) {
        if activo != c.url.path { abrir(c) }
        pedidoIr += 1
        insistir(d, c, pedidoIr, hasta: Date().addingTimeInterval(4))
    }
    private func insistir(_ d: Diseno, _ c: Canvas, _ n: Int, hasta: Date) {
        guard n == pedidoIr else { return }
        let otra = {
            if Date() < hasta { DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { self.insistir(d, c, n, hasta: hasta) } }
            else if n == self.pedidoIr { self.aviso = "Napkin no pudo ir a «\(d.titulo)»." }
        }
        tableros { b in
            guard let t = b?.first(where: { $0["inFront"] as? Bool == true && $0["folder"] as? String == c.url.path }),
                  let id = t["id"] as? String else { return otra() }
            self.pedir("artboard.reveal", ["path": d.id.path], tablero: id) { j, _ in
                guard n == self.pedidoIr else { return }
                let error = j?["error"] as? String
                if j != nil && error == nil { return }
                // Un Napkin anterior no conoce esta operación: queda abierto el tablero, como antes.
                if error?.hasPrefix("Unknown operation") == true { return }
                otra()
            }
        }
    }
    private func pedir(_ op: String, _ cuerpo: [String: Any] = [:], tablero: String? = nil, _ fin: @escaping ([String: Any]?, Error?) -> Void) {
        var r = URLRequest(url: URL(string: "http://127.0.0.1:4318/api/" + op)!)
        r.httpMethod = "POST"; r.timeoutInterval = 1; r.httpBody = try? JSONSerialization.data(withJSONObject: cuerpo)
        if let tablero { r.setValue(tablero, forHTTPHeaderField: "X-Canvas-Board") }
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        URLSession.shared.dataTask(with: r) { d, _, e in
            let j = d.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
            DispatchQueue.main.async { fin(j, e) }
        }.resume()
    }
    /// Los tableros abiertos; vacío si Napkin está cerrado, nil si no contestó.
    private func tableros(_ fin: @escaping ([[String: Any]]?) -> Void) {
        pedir("boards.list") { j, e in
            let cerrado = (e as? URLError)?.code == .cannotConnectToHost
            fin(j?["boards"] as? [[String: Any]] ?? (cerrado ? [] : nil))
        }
    }
    /// Si hay un elemento de un diseño seleccionado en Napkin: ahí ⌘B es negrita.
    func consultarElemento(_ fin: @escaping (Bool) -> Void) { pedir("selection.get") { j, _ in fin(j?["element"] is [String: Any]) } }
    func consultarAbiertos(_ fin: @escaping ([String]?) -> Void) { tableros { fin($0?.compactMap { $0["folder"] as? String }) } }
    func consultarActivo() {
        tableros { b in
            guard let b else { return }
            let f = b.first { $0["inFront"] as? Bool == true }?["folder"] as? String ?? ""
            // Mientras Napkin abre el elegido, todavía contesta el anterior.
            if let a = self.abriendo, a.ruta == f || Date() > a.hasta { self.abriendo = nil }
            if self.abriendo == nil && self.activo != f { self.activo = f }
            self.revisarPendiente(b.compactMap { $0["folder"] as? String })
        }
    }
}

struct Nombre: View {
    @ObservedObject var m: Modelo
    let id: String, nombre: String
    @FocusState private var foco: Bool
    var body: some View {
        if m.editando == id {
            TextField("Nombre", text: $m.borrador).textFieldStyle(.plain).focused($foco).foregroundStyle(Tono.texto)
                .padding(.horizontal, 6).frame(height: 24)
                .background(RoundedRectangle(cornerRadius: 5).fill(Tono.hundido))
                .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(Tono.foco, lineWidth: 1.5))
                .padding(.leading, -6)   // el texto no se corre al empezar a editar
                .onSubmit { m.guardar() }.onExitCommand { m.cancelar() }
                .onAppear { NSApp.activate(ignoringOtherApps: true); DispatchQueue.main.async { foco = true } }
                .onChange(of: foco) { _, f in if !f && m.editando == id { m.guardar() } }
        } else { Text(nombre).lineLimit(1).truncationMode(.tail) }
    }
}

/// Fondo al pasar por encima y al apretar. Con `escala`, el botón además se hunde un poco.
struct Pulsable: ButtonStyle {
    var radio: CGFloat = 6, base = Color.clear, borde = Color.clear, escala = true
    func makeBody(configuration c: Configuration) -> some View { Cuerpo(e: self, c: c) }
    struct Cuerpo: View {
        let e: Pulsable, c: Configuration
        @State private var encima = false
        @Environment(\.isEnabled) private var activo
        var body: some View {
            c.label
                .background { RoundedRectangle(cornerRadius: e.radio).fill(e.base)
                    .overlay(RoundedRectangle(cornerRadius: e.radio).fill(c.isPressed ? Tono.apretado : encima && activo ? Tono.sobre : .clear))
                    .overlay(RoundedRectangle(cornerRadius: e.radio).strokeBorder(e.borde)) }
                .scaleEffect(c.isPressed && e.escala && !Ritmo.reducido ? 0.97 : 1)
                .animation(Ritmo.toque, value: c.isPressed)
                .onHover { encima = $0 }
        }
    }
}

struct Boton: View {
    let icono: String, ayuda: String; var lado: CGFloat = 24; let accion: () -> Void
    var body: some View {
        Button(action: accion) { Image(systemName: icono).font(.system(size: 12, weight: .medium)).frame(width: lado, height: lado).contentShape(Rectangle()) }
            .buttonStyle(Pulsable()).help(ayuda).accessibilityLabel(ayuda)
    }
}

struct Opciones<C: View>: View {
    let ayuda: String; @ViewBuilder let items: () -> C
    var body: some View {
        Menu { items() } label: { Image(systemName: "ellipsis").font(.system(size: 12, weight: .medium)).frame(width: 24, height: 24).contentShape(Rectangle()) }
            .menuStyle(.button).buttonStyle(Pulsable()).menuIndicator(.hidden).fixedSize()
            .help(ayuda).accessibilityLabel(ayuda)
    }
}

/// Las acciones de una fila están siempre a la vista: escondidas hasta pasar el mouse, nadie las encuentra.
struct FilaSeccion: View {
    @ObservedObject var m: Modelo; let s: Seccion
    var cerrada: Bool { m.cerradas.contains(s.id) }
    @ViewBuilder var acciones: some View {
        Button("Nuevo canvas") { m.nueva(en: s.id) }
        Button("Cambiar nombre") { m.empezar(s.id, s.nombre) }
        Divider()
        Button("Borrar sección…", role: .destructive) { m.confirmarBorrado(id: s.id, nombre: s.nombre) }
    }
    var titulo: some View {
        HStack(spacing: 4) {
            Image(systemName: "chevron.right").font(.system(size: 10, weight: .semibold)).rotationEffect(.degrees(cerrada ? 0 : 90)).frame(width: 16)
            Nombre(m: m, id: s.id, nombre: s.nombre)
            if !s.canvases.isEmpty && m.editando != s.id { Text("\(s.canvases.count)").fontWeight(.medium).monospacedDigit().padding(.leading, 2) }
            Spacer(minLength: 0)
        }.font(.system(size: 12, weight: .semibold)).padding(.leading, 4).frame(height: 28).contentShape(Rectangle())
    }
    var body: some View {
        HStack(spacing: 0) {
            if m.editando == s.id { titulo } else {
                Button { m.guardar(); withAnimation(Ritmo.lista) { m.alternar(s.id) } } label: { titulo }
                    .buttonStyle(Pulsable(escala: false)).accessibilityLabel("\(cerrada ? "Expandir" : "Contraer") \(s.nombre)")
            }
            if !s.esSueltos {
                Boton(icono: "plus", ayuda: "Nuevo canvas en \(s.nombre)") { m.nueva(en: s.id) }
                Opciones(ayuda: "Opciones de \(s.nombre)") { acciones }.padding(.trailing, 4)
            }
        }
        .foregroundStyle(Tono.apagado).padding(.top, 4)
        .contextMenu { if !s.esSueltos { acciones } }
    }
}

struct FilaCanvas: View {
    @ObservedObject var m: Modelo; let c: Canvas
    @State private var encima = false
    var activo: Bool { m.activo == c.url.path }
    var abierto: Bool { m.desplegados.contains(c.id) }
    @ViewBuilder var acciones: some View {
        let l = m.disenos(c.url)
        Button("Abrir") { if m.editando == c.id { m.cancelar() } else { m.guardar() }; m.abrir(c) }
        Divider()
        if l.count > 1 {
            Menu("Exportar PDF") {
                Button("Todo el canvas (\(l.count) páginas)") { m.elegirPDF(l.map(\.id), nombre: c.nombre) }
                Divider()
                ForEach(l) { d in Button(d.titulo) { m.elegirPDF([d.id], nombre: d.titulo) } }
            }.disabled(m.exportando)
            Menu("Ver en el navegador") { ForEach(l) { d in Button(d.titulo) { m.verEnNavegador(d.id) } } }
        } else {
            Button("Exportar PDF…") { if let d = l.first { m.elegirPDF([d.id], nombre: d.titulo) } }.disabled(l.isEmpty || m.exportando)
            Button("Ver en el navegador") { if let d = l.first { m.verEnNavegador(d.id) } }.disabled(l.isEmpty)
        }
        Divider()
        Button("Cambiar nombre") { m.empezar(c.id, c.nombre) }
        Button("Mostrar en Finder") { NSWorkspace.shared.activateFileViewerSelecting([c.url]) }
        Divider()
        Button("Borrar canvas…", role: .destructive) { m.confirmarBorrado(id: c.id, nombre: c.nombre) }
    }
    var titulo: some View {
        HStack(spacing: 8) {
            ZStack {
                Tono.hundido
                if let i = m.minis[c.id] {
                    Image(nsImage: i).resizable().interpolation(.high).aspectRatio(contentMode: .fill)
                        .frame(width: 40, height: 26, alignment: .topLeading).transition(.opacity)
                }
            }
            .frame(width: 40, height: 26).clipShape(RoundedRectangle(cornerRadius: 4))
            .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(Color.white.opacity(0.12))).accessibilityHidden(true)
            Nombre(m: m, id: c.id, nombre: c.nombre).frame(maxWidth: .infinity, alignment: .leading)
        }.font(.system(size: 13, weight: .medium)).frame(height: 40).contentShape(Rectangle())
    }
    var body: some View {
        HStack(spacing: 0) {
            Button { withAnimation(Ritmo.lista) { m.desglosar(c.id) } } label: {
                Image(systemName: "chevron.right").font(.system(size: 10, weight: .semibold)).rotationEffect(.degrees(abierto ? 90 : 0))
                    .frame(width: 24, height: 40).contentShape(Rectangle())
            }
            .buttonStyle(Pulsable(escala: false)).foregroundStyle(activo ? Tono.claro : Tono.apagado)
            .opacity(c.disenos > 0 ? 1 : 0).disabled(c.disenos == 0).accessibilityHidden(c.disenos == 0)
            .help(abierto ? "Ocultar los diseños" : "Ver los diseños").accessibilityLabel("\(abierto ? "Contraer" : "Expandir") \(c.nombre)")
            if m.editando == c.id { titulo.padding(.trailing, 8) } else {
                Button { m.guardar(); m.abrir(c) } label: { titulo }.buttonStyle(.plain)
                    .help(c.nombre).accessibilityAddTraits(activo ? .isSelected : [])
                HStack(spacing: 2) {
                    if c.disenos > 0 { Text("\(c.disenos)").font(.system(size: 12, weight: .medium)).monospacedDigit().help(c.disenos == 1 ? "1 diseño" : "\(c.disenos) diseños") }
                    Opciones(ayuda: "Opciones de \(c.nombre)") { acciones }
                }.padding(.leading, 6).padding(.trailing, 4).foregroundStyle(activo ? Tono.claro : Tono.apagado)
            }
        }
        .foregroundStyle(Tono.texto)
        // Sin animación: elegir un canvas se hace todo el tiempo y tiene que sentirse inmediato.
        .background(RoundedRectangle(cornerRadius: 7).fill(activo ? Tono.elegido : encima ? Tono.sobre : .clear))
        .onHover { encima = $0 }
        .contextMenu { acciones }
    }
}

/// Un diseño de un canvas desplegado. El clic abre su canvas y va hasta él.
struct FilaDiseno: View {
    @ObservedObject var m: Modelo; let c: Canvas; let d: Diseno
    @State private var encima = false
    @ViewBuilder var acciones: some View {
        Button("Exportar PDF…") { m.elegirPDF([d.id], nombre: d.titulo) }.disabled(m.exportando)
        Button("Ver en el navegador") { m.verEnNavegador(d.id) }
        Button("Mostrar en Finder") { NSWorkspace.shared.activateFileViewerSelecting([d.id]) }
    }
    var body: some View {
        HStack(spacing: 0) {
            Button { m.guardar(); m.ir(a: d, en: c) } label: {
                Text(d.titulo).font(.system(size: 12, weight: .medium)).lineLimit(1).truncationMode(.tail)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(.leading, 10).frame(height: 28).contentShape(Rectangle())
            }.buttonStyle(.plain).foregroundStyle(encima ? Tono.texto : Tono.claro).help(d.titulo)
            Opciones(ayuda: "Opciones de \(d.titulo)") { acciones }.padding(.leading, 6).padding(.trailing, 4).foregroundStyle(Tono.apagado)
        }
        .background(RoundedRectangle(cornerRadius: 6).fill(encima ? Tono.sobre : .clear))
        .onHover { encima = $0 }
        .contextMenu { acciones }
    }
}

struct Compartir: View {
    @ObservedObject var m: Modelo
    func etiqueta(_ t: String, _ i: String, ocupado: Bool = false) -> some View {
        HStack(spacing: 8) {
            ZStack {
                if ocupado { ProgressView().controlSize(.small).scaleEffect(0.8).transition(.opacity) }
                else { Image(systemName: i).foregroundStyle(Tono.apagado).transition(.opacity) }
            }.frame(width: 16, height: 16)
            Text(t).lineLimit(1); Spacer(minLength: 0)
        }
        .font(.system(size: 13, weight: .medium)).padding(.horizontal, 10).frame(height: 32).contentShape(Rectangle())
        .animation(Ritmo.toque, value: ocupado)
    }
    var body: some View {
        let c = m.canvasActivo, l = c.map { m.disenos($0.url) } ?? []
        VStack(alignment: .leading, spacing: 6) {
            Text(c == nil ? "Abre un canvas para compartirlo" : l.isEmpty ? "«\(c!.nombre)» está vacío" : c!.nombre)
                .font(.system(size: 12, weight: .medium)).foregroundStyle(Tono.apagado).lineLimit(1).truncationMode(.middle).padding(.horizontal, 4)
            Group {
                if let c, l.count > 1 {
                    Menu {
                        Button("Todo el canvas (\(l.count) páginas)") { m.elegirPDF(l.map(\.id), nombre: c.nombre) }
                        Divider()
                        ForEach(l) { d in Button(d.titulo) { m.elegirPDF([d.id], nombre: d.titulo) } }
                    } label: { pdf }.disabled(m.exportando)
                    Menu { ForEach(l) { d in Button(d.titulo) { m.verEnNavegador(d.id) } } } label: { etiqueta("Ver en el navegador", "safari") }
                } else {
                    Button { if let d = l.first { m.elegirPDF([d.id], nombre: d.titulo) } } label: { pdf }.disabled(m.exportando)
                    Button { if let d = l.first { m.verEnNavegador(d.id) } } label: { etiqueta("Ver en el navegador", "safari") }
                }
            }
            .menuStyle(.button).menuIndicator(.hidden).buttonStyle(Pulsable(radio: 7, base: Tono.elevado, borde: Tono.borde))
            .disabled(l.isEmpty).opacity(l.isEmpty ? 0.45 : 1)
        }.padding(.top, 10)
    }
    var pdf: some View { etiqueta(m.exportando ? "Exportando…" : "Exportar PDF", "square.and.arrow.up", ocupado: m.exportando) }
}

struct Barra: View {
    @ObservedObject var m: Modelo
    var body: some View {
        Group {
            if m.plegada {
                Boton(icono: "sidebar.left", ayuda: "Mostrar los diseños (⌘B)", lado: 32) { m.desplegar() }
                    .background(RoundedRectangle(cornerRadius: 8).fill(Tono.panel))
                    .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Tono.borde).allowsHitTesting(false))
                    .foregroundStyle(Tono.texto)
            } else {
                // Sale del borde que toca: el de la pantalla si tapa el tablero, el de la ventana si está al lado.
                abierta
                    .padding(.horizontal, margen).padding(.bottom, margen)
                    .offset(x: m.corrida && !Ritmo.reducido ? (m.encima ? -1 : 1) * (ancho + margen * 2) : 0)
                    .opacity(m.corrida && Ritmo.reducido ? 0 : 1)
            }
        }.environment(\.colorScheme, .dark)
    }
    var lista: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(m.secciones) { s in
                FilaSeccion(m: m, s: s)
                if !m.cerradas.contains(s.id) {
                    ForEach(s.canvases) { c in
                        FilaCanvas(m: m, c: c).transition(.opacity)
                        if m.desplegados.contains(c.id) && c.disenos > 0 {
                            VStack(spacing: 0) { ForEach(m.disenos(c.url)) { FilaDiseno(m: m, c: c, d: $0) } }
                                .padding(.leading, 13)
                                .overlay(alignment: .leading) { Tono.borde.frame(width: 1).padding(.vertical, 4) }
                                .padding(.leading, 12).padding(.bottom, 4).transition(.opacity)
                        }
                    }
                    if s.canvases.isEmpty {
                        Text("Sin canvas todavía").font(.system(size: 12, weight: .medium)).foregroundStyle(Tono.apagado)
                            .padding(.leading, 24).frame(height: 32).transition(.opacity)
                    }
                }
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
    var abierta: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 0) {
                Text("Diseños").font(.system(size: 13, weight: .semibold)).foregroundStyle(Tono.texto); Spacer()
                Boton(icono: "sidebar.left", ayuda: "Ocultar la barra (⌘B)", lado: 28) { m.plegar() }
            }.foregroundStyle(Tono.apagado).padding(.leading, 8).frame(height: 32).padding(.bottom, 4)
            // La lista ocupa todo el alto que sobra; los botones quedan fijos abajo.
            // Sin barra de desplazamiento: con un mouse conectado ocupa ancho, y las filas se angostaban al desplegar.
            ScrollView { lista }.scrollIndicators(.never).frame(maxHeight: .infinity)
            Button { m.nueva(en: nil) } label: {
                Label("Nueva sección", systemImage: "plus").font(.system(size: 13, weight: .medium)).lineLimit(1)
                    .frame(maxWidth: .infinity).frame(height: 32).contentShape(Rectangle())
            }.buttonStyle(Pulsable(radio: 7, borde: Tono.borde)).padding(.top, 8)
            if let a = m.aviso {
                HStack(alignment: .top, spacing: 4) {
                    Text(a).font(.system(size: 12, weight: .medium)).fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 4)
                    Boton(icono: "xmark", ayuda: "Cerrar el aviso") { m.cerrarAviso() }.foregroundStyle(Tono.apagado)
                }
                .padding(.leading, 10).padding(.trailing, 4).padding(.vertical, 4)
                .background(RoundedRectangle(cornerRadius: 7).fill(Tono.hundido)).padding(.top, 8).transition(.opacity)
            }
            Compartir(m: m)
        }
        .foregroundStyle(Tono.texto).padding(6)
        .animation(Ritmo.entrada, value: m.aviso)
        // Al abrir, lo de adentro termina de acomodarse apenas después que la barra.
        .offset(x: m.corrida && !Ritmo.reducido ? (m.encima ? -28 : 28) : 0).opacity(m.corrida ? 0 : 1)
        .animation(m.corrida ? Ritmo.curva(Ritmo.salida) : Ritmo.asiento, value: m.corrida)
        .frame(width: ancho).clipped()
        .background(RoundedRectangle(cornerRadius: 10).fill(Tono.panel).shadow(color: .black.opacity(0.35), radius: 4, y: 2))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Tono.borde).allowsHitTesting(false))
    }
}

final class Panel: NSPanel { override var canBecomeKey: Bool { true } }
/// Napkin toma el foco cada vez que se abre un canvas. Sin esto, el clic siguiente solo enfoca la barra y se pierde.
final class Contenido: NSHostingView<Barra> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    // El tamaño de la ventana lo decide `seguir`; si no, SwiftUI la achica al plegar y la barra reabre cortada.
    required init(rootView: Barra) { super.init(rootView: rootView); sizingOptions = [] }
    @available(*, unavailable) required init?(coder: NSCoder) { nil }
}

/// ⌘B en todo el sistema, solo mientras está `puesto`. No necesita permiso de Accesibilidad.
final class Atajo {
    private var tecla: EventHotKeyRef?
    private let accion: () -> Void
    init(_ accion: @escaping () -> Void) {
        self.accion = accion
        var tipo = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, _, yo in
            Unmanaged<Atajo>.fromOpaque(yo!).takeUnretainedValue().accion(); return noErr
        }, 1, &tipo, Unmanaged.passUnretained(self).toOpaque(), nil)
    }
    var puesto: Bool {
        get { tecla != nil }
        set {
            if newValue, tecla == nil {
                RegisterEventHotKey(UInt32(kVK_ANSI_B), UInt32(cmdKey), EventHotKeyID(signature: 0x6E61_706B, id: 1), GetApplicationEventTarget(), 0, &tecla)
            } else if !newValue, let t = tecla { UnregisterEventHotKey(t); tecla = nil }
        }
    }
}

final class Delegado: NSObject, NSApplicationDelegate {
    let m = Modelo(); var panel: Panel!; var vista = false; var pasos = 0
    var tablero = NSRect.zero, entro = false
    var atajo: Atajo!, negrita = false   // negrita: ⌘B es de Napkin, porque hay un elemento seleccionado
    func applicationDidFinishLaunching(_ n: Notification) {
        panel = Panel(contentRect: .init(x: 0, y: 0, width: ancho, height: 600), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false; panel.backgroundColor = .clear; panel.level = .floating; panel.hidesOnDeactivate = false; panel.hasShadow = false
        panel.collectionBehavior = [.fullScreenAuxiliary, .moveToActiveSpace]
        panel.contentView = Contenido(rootView: Barra(m: m))
        try? FileManager.default.createDirectory(at: raiz, withIntermediateDirectories: true)
        m.corrida = true   // la primera vez que se ve, entra
        m.acomodar = { [weak self] in self?.seguir() }
        m.recargar()
        if napkin() == nil {
            let conf = NSWorkspace.OpenConfiguration(); conf.environment = ["NAPKIN_NO_UPDATE_CHECK": "1"]
            NSWorkspace.shared.openApplication(at: napkinApp, configuration: conf) { _, e in
                if let e { NSLog("No se pudo abrir Napkin: %@", e.localizedDescription) }
            }
        }
        atajo = Atajo { [weak self] in self?.m.alternarBarra() }
        // Al pasar a otra app, ⌘B se devuelve en el momento.
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] _ in self?.seguir() }
        let t = Timer(timeInterval: 0.2, repeats: true) { [weak self] _ in self?.seguir() }
        RunLoop.main.add(t, forMode: .common)
        // Cuando tapa el tablero, la barra se pliega al hacer clic en él, para no estorbar al diseño.
        NSEvent.addGlobalMonitorForEvents(matching: .leftMouseDown) { [weak self] _ in
            guard let self, self.panel.isVisible, self.m.encima, self.tablero.contains(NSEvent.mouseLocation) else { return }
            self.m.plegar()
        }
    }
    func napkin() -> NSRunningApplication? {
        NSWorkspace.shared.runningApplications.first { $0.executableURL?.lastPathComponent == "napkin" && $0.activationPolicy == .regular }
    }
    func seguir() {
        pasos += 1
        guard let app = napkin() else { atajo.puesto = false; panel.orderOut(nil); if vista { NSApp.terminate(nil) }; return }
        vista = true
        let frente = NSWorkspace.shared.frontmostApplication?.processIdentifier
        guard frente == app.processIdentifier || frente == getpid(), let v = ventana(app.processIdentifier) else { atajo.puesto = false; panel.orderOut(nil); return }
        atajo.puesto = !negrita
        m.consultarElemento { [weak self] hay in self?.negrita = hay }
        if pasos % 2 == 0 { m.consultarActivo() }
        if pasos % 15 == 0 { m.recargar() }
        let alto = NSScreen.screens.first?.frame.height ?? 0
        let pantalla = NSScreen.screens.first { $0.frame.contains(NSPoint(x: v.midX, y: alto - v.midY)) }?.frame ?? .zero
        // Al lado de la ventana si hay lugar; si no, sobre su borde izquierdo, debajo de las pestañas y de los controles
        // de Napkin. Plegada, el botón queda en esa misma esquina, debajo de Find.
        let ancha = ancho + margen * 2, fuera = v.minX - pantalla.minX >= ancha
        m.encima = !fuera
        tablero = NSRect(x: v.minX, y: alto - v.maxY, width: v.width, height: v.height - altoPestanas - altoControles)
        let f: NSRect
        if m.plegada { f = NSRect(x: v.minX + margen, y: alto - v.minY - altoPestanas - altoControles - 32, width: 32, height: 32) }
        else if fuera { f = NSRect(x: v.minX - ancha, y: alto - v.maxY, width: ancha, height: v.height) }
        else { f = NSRect(x: v.minX, y: alto - v.maxY, width: ancha, height: v.height - altoPestanas - altoControles) }
        if panel.frame != f { panel.setFrame(f, display: true) }
        if !panel.isVisible { panel.orderFront(nil) }
        if !entro { entro = true; DispatchQueue.main.async { self.m.entrar() } }
    }
    func ventana(_ pid: pid_t) -> CGRect? {
        let l = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        return l.filter { $0[kCGWindowOwnerPID as String] as? pid_t == pid && $0[kCGWindowLayer as String] as? Int == 0 }
            .compactMap { ($0[kCGWindowBounds as String] as? NSDictionary).flatMap { CGRect(dictionaryRepresentation: $0) } }
            .first { $0.width > 400 && $0.height > 300 }
    }
}

let app = NSApplication.shared
let delegado = Delegado()
app.delegate = delegado
app.setActivationPolicy(.accessory)
app.run()
