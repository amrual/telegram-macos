import TelegramCore; import InputDataUI
import SwiftSignalKit; import ChatHistoryModel; import MediaRecorder
import HiddenChats

enum ChatTask: Hashable {
    case addMembers, appearance, buttonCallback, comments, composerFocus, composerMessages, date, deleteChat, editedMedia, editedMessage, editedPhoto, failures, focus
    case joinRequests, jump, linkPreview, members, messagesToDelete, nextUnseen, peek, phoneNumber, reading, readingReactions, recording
    case profileSearch, profilePollRefreshes
    case report, rewrite, selectRange, selectedMessages, selection, sidebarFocus, slowMode, suggestions, topic, unblock, walletAddress
    case pin(EngineMessage.Id), poll(EngineMessage.Id), transcription(EngineMessage.Id)
}

extension ChatController {
    func run(_ task: ChatTask, _ work: Disposable?) { tasks.set(work, forKey: task) }

    func cancel(_ task: ChatTask) { tasks.set(nil, forKey: task) }

    func cleanup() {
        if didCleanup {
            return
        }
        didCleanup = true
        if chatInteraction.isProfileTab {
            let requests = profilePollRequests.values
            profilePollRequests.removeAll()
            requests.forEach { $0.dispose() }
        } else {
            cancelAlwaysUseAIRequest()
        }
        chatInteraction.invalidateDeferredSendActions()

        visibleMessagesWork?.cancel()
        readMetricsManager?.finalizeAll()
        loader?.close()
        presentationUpdatesDisposable.dispose()
        contextQueryState?.1.dispose()
        self.urlPreviewQueryState?.1.dispose()
        if !chatInteraction.isProfileTab { context.addRecentlyUsedPeer(peerId: chatInteraction.peerId) }
        context.account.viewTracker.endMessageCounterContext(context: ObjectIdentifier(self).hashValue)
        let removals = PendingChatRemovals.get(context), recording = chatInteraction.presentation.recordingState, peerId = chatInteraction.peerId
        if let recording, chatInteraction.storesDraft, removals.hidden.contains(peerId) {
            let kept = recording.keep(in: chatLocation, context: context)
            _ = (removals.committed.signal() |> filter { $0 == peerId } |> take(1)).start(next: { [context, chatLocation] _ in
                _ = kept.wait(timeout: .now() + 1); ChatRecordingState.forget(in: chatLocation, context: context)
            })
            kept.notify(queue: .main, execute: recording.cancel)
        } else { recording?.cancel() }
        localVoiceTranscriptionRequests.values.forEach { $0.dispose() }
        presentationDisposable.dispose()
        tasks.dispose()
        codeSyntaxHighlightDisposables.values.forEach { $0.dispose() }
        removeCaptureExclusion()
    }

    func releaseHiddenChat() {
        let context = self.context
        let peerId = chatLocation.peerId
        let analyticsContext = chatInteraction.captureAnalyticsContext()
        let realPeer = context.engine.data.get(TelegramEngine.EngineData.Item.Peer.Peer(id: peerId))
        _ = HiddenChatsContext.context(for: context.account).releaseFromMain(peerId).start()
        _ = (realPeer |> deliverOnMainQueue).start(next: { peer in
            if case let .channel(channel)? = peer, channel.participationStatus != .member {
                joinChannel(context: context, peerId: peerId, analyticsContext: analyticsContext)
            }
            LoomScreens.open("chat.screen", context: context, state: ["peerId": .int(Int(peerId.toInt64()))], presentation: .push)
        })
    }
}
