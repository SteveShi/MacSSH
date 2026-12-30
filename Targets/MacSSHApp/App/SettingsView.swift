import SwiftUI

struct SettingsView: View {
    @Bindable var settings: AppSettings
    @Bindable var model: AppModel

    @SceneStorage("settingsSelectedTab") private var selectedCategory: SettingsCategory = .general
    @State private var searchText = ""
    @State private var activeThemeTarget: SettingsThemePickerTarget?

    private var trimmedSearch: String {
        searchText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var matchingSearchItems: [SettingsSearchItem] {
        SettingsSearchItem.search(trimmedSearch)
    }

    var body: some View {
        NavigationSplitView {
            SettingsSidebarList(
                selectedCategory: $selectedCategory,
                searchText: trimmedSearch,
                searchResults: matchingSearchItems
            )
            .navigationSplitViewColumnWidth(min: 185, ideal: 205, max: 230)
            .toolbar(removing: .sidebarToggle)
        } detail: {
            SettingsDetailContainer(
                category: selectedCategory,
                settings: settings,
                model: model,
                activeThemeTarget: $activeThemeTarget
            )
            .navigationTitle(selectedCategory.label)
            .frame(minWidth: 460, idealWidth: 495)
        }
        .navigationSplitViewStyle(.balanced)
        .searchable(
            text: $searchText,
            placement: .sidebar,
            prompt: Text(String(localized: "Search Settings"))
        )
        .onChange(of: searchText) { _, newValue in
            syncSelectionForSearch(newValue)
        }
        .frame(minWidth: 700, idealWidth: 720, minHeight: 560, idealHeight: 580)
        // Hoisted to the SettingsView root so modal sheets present cleanly above the split container.
        .sheet(item: $activeThemeTarget) { target in
            switch target {
            case .dark:
                ThemePickerView(selectedThemeName: $settings.selectedDarkThemeName, isDarkTarget: true)
            case .light:
                ThemePickerView(selectedThemeName: $settings.selectedLightThemeName, isDarkTarget: false)
            }
        }
    }

    private func syncSelectionForSearch(_ query: String) {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if !selectedCategory.matches(query: trimmed),
           let firstMatch = SettingsSearchItem.search(trimmed).first?.category
               ?? SettingsCategory.allCases.first(where: { $0.matches(query: trimmed) }) {
            selectedCategory = firstMatch
        }
    }
}

private struct SettingsSidebarList: View {
    @Binding var selectedCategory: SettingsCategory
    let searchText: String
    let searchResults: [SettingsSearchItem]

    var body: some View {
        List(selection: $selectedCategory) {
            if searchText.isEmpty {
                ForEach(SettingsCategory.allCases) { category in
                    SettingsSidebarRow(category: category)
                        .tag(category)
                }
            } else if searchResults.isEmpty {
                ContentUnavailableView(
                    String(localized: "No Matching Settings"),
                    systemImage: "magnifyingglass"
                )
                .listRowBackground(Color.clear)
            } else {
                ForEach(searchResults) { item in
                    Button {
                        selectedCategory = item.category
                    } label: {
                        HStack(spacing: 10) {
                            SettingsSidebarBadge(icon: item.category.icon, color: item.category.badgeColor)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(item.title)
                                    .lineLimit(1)
                                Text(item.category.label)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer(minLength: 0)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .tag(item.category)
                }
            }
        }
        .listStyle(.sidebar)
    }
}

private struct SettingsSidebarRow: View {
    let category: SettingsCategory

    var body: some View {
        HStack(spacing: 10) {
            SettingsSidebarBadge(icon: category.icon, color: category.badgeColor)
            Text(category.label)
                .lineLimit(1)
        }
        .padding(.vertical, 2)
    }
}

private struct SettingsDetailContainer: View {
    let category: SettingsCategory
    @Bindable var settings: AppSettings
    let model: AppModel
    @Binding var activeThemeTarget: SettingsThemePickerTarget?

    var body: some View {
        Group {
            switch category {
            case .general:
                GeneralSettingsPane(settings: settings, model: model)
            case .appearance:
                AppearanceSettingsPane(settings: settings, activeThemeTarget: $activeThemeTarget)
            case .terminal:
                TerminalSettingsPane(settings: settings, model: model)
            case .sftp:
                SFTPSettingsPane(settings: settings)
            case .data:
                DataSettingsPane(model: model)
            case .sync:
                SyncSettingsPane(settings: settings, model: model)
            case .about:
                AboutSettingsPane()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
