import SwiftUI
import MapKit

struct DestinationSearchSheet: View {
    @EnvironmentObject private var navigationManager: NavigationManager
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section("Tìm địa chỉ (MKLocalSearch)") {
                    HStack(spacing: 8) {
                        Image(systemName: "magnifyingglass")
                            .foregroundStyle(.secondary)
                        TextField("Nhập tên đường, địa điểm...", text: $navigationManager.searchQuery)
                            .textInputAutocapitalization(.words)
                            .submitLabel(.search)
                            .onSubmit {
                                navigationManager.searchDestinations()
                            }

                        if navigationManager.isSearching {
                            ProgressView()
                                .scaleEffect(0.8)
                        } else if !navigationManager.searchQuery.isEmpty {
                            Button {
                                navigationManager.searchQuery = ""
                                navigationManager.searchResults = []
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .foregroundStyle(.secondary)
                            }
                            .buttonStyle(.plain)
                        }
                    }

                    Button {
                        navigationManager.searchDestinations()
                    } label: {
                        Label("Tìm kiếm trên bản đồ", systemImage: "location.magnifyingglass")
                            .font(.subheadline.weight(.semibold))
                    }
                    .disabled(navigationManager.searchQuery.trimmingCharacters(in: .whitespaces).isEmpty)
                }

                if !navigationManager.searchResults.isEmpty {
                    Section("Kết quả tìm kiếm") {
                        ForEach(Array(navigationManager.searchResults.enumerated()), id: \.offset) { _, item in
                            Button {
                                let name = item.name ?? item.placemark.title ?? "Điểm đến"
                                navigationManager.selectDestination(
                                    name: name,
                                    coordinate: item.placemark.coordinate
                                )
                                dismiss()
                            } label: {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(item.name ?? "Địa điểm")
                                        .font(.body.weight(.medium))
                                        .foregroundStyle(.primary)
                                    if let address = item.placemark.title {
                                        Text(address)
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                            .lineLimit(2)
                                    }
                                }
                                .padding(.vertical, 2)
                            }
                        }
                    }
                }

                Section("Điểm đến mẫu (Demo nhanh)") {
                    ForEach(NavigationManager.demoDestinations, id: \.name) { preset in
                        Button {
                            navigationManager.selectDestination(
                                name: preset.name,
                                coordinate: preset.coordinate
                            )
                            dismiss()
                        } label: {
                            HStack(spacing: 12) {
                                Image(systemName: "mappin.circle.fill")
                                    .font(.title3)
                                    .foregroundStyle(Color(red: 0.14, green: 0.78, blue: 0.42))
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(preset.name)
                                        .font(.body.weight(.medium))
                                        .foregroundStyle(.primary)
                                    Text(preset.subtitle)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                            .padding(.vertical, 2)
                        }
                    }
                }
            }
            .navigationTitle("Chọn điểm đến")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Đóng") { dismiss() }
                }
            }
        }
    }
}
