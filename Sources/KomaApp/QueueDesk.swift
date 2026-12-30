import AppKit
import Foundation
import Observation
import KomaRender
import KomaCore

@MainActor @Observable final class QueueDesk {
    var queue:RenderQueue?
    var rows=[RenderQueue.Ticket]()
    var message=""
    var issue=""
    var working:RenderQueue.Ticket?
    var active=false
    var waitingForMore=false
    var chooseList=false
    var current=OutputRecipe()
    var lastAudit:(UUID,Int,QualityAudit)?
    private var revision=0
    @ObservationIgnored private var loop:Task<Void,Never>?
    @ObservationIgnored private var loading=false
    var shared:Bool { queue?.mode == .shared }
    var waiting:Int { rows.filter { $0.state == .waiting }.count }
    static var local:URL {
        #if DEBUG
        if ProcessInfo.processInfo.environment["KOMA_FOLDER"] != nil { return Editor.folder.appendingPathComponent(".render-queue",isDirectory:true) }
        #endif
        return FileManager.default.urls(for:.applicationSupportDirectory,in:.userDomainMask)[0]
            .appendingPathComponent("Koma/Render Queue",isDirectory:true)
    }
    func from(_ settings:ExportSettings) {
        var spec=OutputRecipe()
        spec.settings=settings
        spec.format=settings.format == .audio ? .aac : (OutputRecipe.Format(rawValue:settings.format.rawValue) ?? .h264)
        current=spec;chooseList=false
    }
    func use(_ folder:URL? = nil) async {
        guard !active else { return }
        let root=folder ?? Self.local,mode:RenderQueue.Mode=folder == nil ? .local : .shared
        revision+=1;let mine=revision
        do {
            let next=try await Task.detached(priority:.userInitiated) { try RenderQueue(at:root,mode:mode) }.value
            guard mine==revision else { return }
            queue=next;rows=[];issue="";message=""
            await reload()
        } catch { issue=error.localizedDescription }
    }
    func reload() async {
        guard let queue,!loading else { return }
        let mine=revision
        loading=true;defer { loading=false }
        do {
            let result=try await Task.detached(priority:.utility) { try queue.list() }.value
            guard mine==revision else { return }
            rows=result.tickets
            if !result.unreadable.isEmpty { issue="\(result.unreadable.count) 件を読み込めません。キューフォルダの内容を確認してください。" }
        } catch { issue=error.localizedDescription }
    }
    func command(_ row:RenderQueue.Ticket,_ action:RenderQueue.Command) {
        guard let queue else { return }
        issue="";message=""
        Task {
            do {
                try await Task.detached(priority:.userInitiated) { try queue.control(row.id,action) }.value
                await reload()
            } catch { issue=error.localizedDescription }
        }
    }
    func start(_ id:UUID? = nil,continuous:Bool = false) {
        guard !active,let queue else { return }
        active=true;issue="";message="";waitingForMore=continuous
        let machine=Host.current().localizedName ?? "この Mac"
        loop=Task { [weak self] in
            guard let self else { return }
            defer { working=nil;active=false;loop=nil;waitingForMore=false }
            var success=0,failed=0
            do {
                repeat {
                    try Task.checkCancellation()
                    let row=try await queue.workOne(machine:machine,only:id) { [weak self] next in
                        Task { @MainActor in
                            guard let self,self.active else { return }
                            if let i=self.rows.firstIndex(where:{ $0.id==next.id }) { self.rows[i]=next }
                            self.working=next.state == .running ? next : nil
                        }
                    }
                    await reload()
                    if let row {
                        if row.state == .done { success+=1 }
                        if row.state == .failed { failed+=1 }
                        if id != nil { break }
                    } else if continuous {
                        message="共有フォルダに届くジョブを待っています。"
                        try await Task.sleep(for:.seconds(3))
                    } else { break }
                } while !Task.isCancelled
                message="処理を終えました。完了 \(success) 件、エラー \(failed) 件"
            } catch is CancellationError { message="キューを停止しました。" }
            catch { issue=error.localizedDescription }
            await reload()
        }
    }
    func stop() { loop?.cancel();message="処理を停止しています。" }
    func finish() async { stop();await loop?.value }
    func reveal(_ row:RenderQueue.Ticket) {
        guard let queue else { return }
        let target=queue.destination(row)
        if FileManager.default.fileExists(atPath:target.path) { NSWorkspace.shared.activateFileViewerSelecting([target]) }
        else { issue="作成済みの出力を見つけられません。" }
    }
    func load(_ row:RenderQueue.Ticket) {
        guard let queue else { return }
        Task {
            do {
                current=try await Task.detached(priority:.userInitiated) { try queue.recipe(row.id) }.value
                current.settings.range=nil;chooseList=false;message="出力範囲を除く設定を読み込みました。"
            } catch { issue=error.localizedDescription }
        }
    }
}
