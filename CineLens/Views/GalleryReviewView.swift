import AVKit
import SwiftUI

/// In-app darkroom viewer for reviewing and sharing captured cinematic photos and videos.
struct GalleryReviewView: View {
    let items: [CapturedMediaItem]
    @Environment(\.dismiss) private var dismiss
    @State private var selectedItem: CapturedMediaItem?
    @State private var player: AVPlayer?

    var body: some View {
        NavigationStack {
            ZStack {
                Color.black.ignoresSafeArea()

                if items.isEmpty {
                    VStack(spacing: 12) {
                        Image(systemName: "film.stack")
                            .font(.system(size: 42))
                            .foregroundColor(.amberCinema.opacity(0.8))
                        Text("Belum ada foto atau video sinematik")
                            .font(.headline)
                            .foregroundColor(.white)
                        Text("Ambil foto atau rekam video dengan Rack Focus untuk melihat hasilnya di sini.")
                            .font(.subheadline)
                            .foregroundColor(.white.opacity(0.65))
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 32)
                    }
                } else {
                    VStack(spacing: 12) {
                        if let active = selectedItem ?? items.first {
                            mediaViewer(for: active)
                                .frame(maxHeight: 480)
                                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                                .padding(.horizontal)

                            HStack {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(active.type == .video ? "VIDEO SINEMATIK" : "FOTO SINEMATIK")
                                        .font(.system(size: 11, weight: .bold, design: .monospaced))
                                        .foregroundColor(.amberCinema)
                                    Text(active.metadataSummary)
                                        .font(.system(size: 12, weight: .medium))
                                        .foregroundColor(.white.opacity(0.85))
                                }
                                Spacer()
                                ShareLink(item: active.localURL) {
                                    Label("Bagikan", systemImage: "square.and.arrow.up")
                                        .font(.system(size: 12, weight: .bold))
                                        .foregroundColor(.black)
                                        .padding(.horizontal, 12)
                                        .padding(.vertical, 8)
                                        .background(Color.amberCinema)
                                        .clipShape(Capsule())
                                }
                            }
                            .padding(.horizontal)
                        }

                        // Thumbnail Strip
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 10) {
                                ForEach(items) { item in
                                    let isSelected = (selectedItem ?? items.first)?.id == item.id
                                    Button {
                                        select(item)
                                    } label: {
                                        ZStack(alignment: .bottomTrailing) {
                                            if let thumb = item.thumbnail {
                                                Image(uiImage: thumb)
                                                    .resizable()
                                                    .scaledToFill()
                                            } else {
                                                Color.white.opacity(0.1)
                                            }
                                            if item.type == .video {
                                                Image(systemName: "play.fill")
                                                    .font(.system(size: 10))
                                                    .foregroundColor(.white)
                                                    .padding(4)
                                                    .background(Color.black.opacity(0.65))
                                                    .clipShape(Circle())
                                                    .padding(4)
                                            }
                                        }
                                        .frame(width: 68, height: 68)
                                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                                        .overlay(
                                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                                .stroke(isSelected ? Color.amberCinema : Color.clear, lineWidth: 2)
                                        )
                                    }
                                }
                            }
                            .padding(.horizontal)
                        }
                    }
                }
            }
            .navigationTitle("Galeri CineLens")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Tutup") { dismiss() }
                        .foregroundColor(.amberCinema)
                }
            }
            .onAppear {
                if let first = items.first {
                    select(first)
                }
            }
            .onDisappear {
                player?.pause()
                player = nil
            }
        }
    }

    @ViewBuilder
    private func mediaViewer(for item: CapturedMediaItem) -> some View {
        if item.type == .video {
            if let player {
                VideoPlayer(player: player)
            } else {
                Color.black
            }
        } else if let image = item.thumbnail ?? UIImage(contentsOfFile: item.localURL.path) {
            Image(uiImage: image)
                .resizable()
                .scaledToFit()
        } else {
            Color.black
        }
    }

    private func select(_ item: CapturedMediaItem) {
        selectedItem = item
        player?.pause()
        if item.type == .video {
            let newPlayer = AVPlayer(url: item.localURL)
            player = newPlayer
            newPlayer.play()
        } else {
            player = nil
        }
    }
}
