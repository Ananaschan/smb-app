import SwiftUI
import UIKit

struct FileThumbnailView: View {
    let item: RemoteItem
    let server: SMBServer
    let share: String
    let service: SMBFileService

    var body: some View {
        Group {
            if item.isImage {
                SMBRemoteThumbnail(item: item, service: service)
            } else if item.isDirectory {
                iconTile(systemImage: "folder.fill")
            } else if item.isVideo {
                SMBVideoThumbnail(item: item, server: server, share: share)
            } else {
                iconTile(systemImage: item.isSubtitle ? "captions.bubble.fill" : "doc.fill")
            }
        }
    }

    private func iconTile(systemImage: String) -> some View {
        ZStack {
            Rectangle()
                .fill(Color(.secondarySystemBackground))
            Image(systemName: systemImage)
                .font(.system(size: 40))
                .foregroundStyle(.secondary)
        }
    }
}

struct SMBRemoteThumbnail: View {
    let item: RemoteItem
    let service: SMBFileService

    @State private var image: UIImage?
    @State private var failed = false

    var body: some View {
        ZStack {
            Rectangle()
                .fill(Color(.secondarySystemBackground))
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
            } else if failed {
                Image(systemName: "photo")
                    .font(.system(size: 32))
                    .foregroundStyle(.secondary)
            } else {
                ProgressView()
            }
        }
        .clipped()
        .task {
            guard image == nil, !failed else {
                return
            }
            let result = try? await ImageLoader.shared.thumbnail(
                for: item,
                service: service
            )
            guard !Task.isCancelled else { return }
            if let result {
                image = result
            } else {
                failed = true
            }
        }
    }
}

/// 视频缩略图在 VLC 截帧就绪前显示播放图标。
struct SMBVideoThumbnail: View {
    let item: RemoteItem
    let server: SMBServer
    let share: String

    @State private var image: UIImage?
    @State private var failed = false

    var body: some View {
        ZStack {
            Rectangle()
                .fill(Color(.secondarySystemBackground))
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
            } else {
                Image(systemName: "play.circle")
                    .font(.system(size: 34))
                    .foregroundStyle(.secondary)
            }
        }
        .clipped()
        .task {
            guard image == nil, !failed else {
                return
            }
            let result = await VideoThumbnailService.shared.thumbnail(
                for: item,
                server: server,
                share: share
            )
            guard !Task.isCancelled else { return }
            if let result {
                image = result
            } else {
                failed = true
            }
        }
    }
}
