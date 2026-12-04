import CatalogCore
import SwiftUI

/// Popover for picking which storage backend a Bucket report displays.
struct BucketPickerPopover: ViewModifier {
  @ObservedObject var model: GalleryModel
  @Binding var isPresented: Bool

  func body(content: Content) -> some View {
    content
      .popover(isPresented: $isPresented, arrowEdge: .bottom) {
        BucketPickerView(
          backends: model.domainBackends,
          selectedSlug: model.notInLibrary.activeBackend?.slug ?? model.notInLibrary.selectedBackendSlug,
          choose: { slug in
            isPresented = false
            Task { await model.notInLibrary.selectBackend(slug) }
          })
      }
  }
}

struct BucketPickerView: View {
  let backends: [DomainBackend]
  let selectedSlug: String?
  let choose: (String) -> Void

  @State private var hoveredSlug: String?

  var body: some View {
    VStack(alignment: .leading, spacing: DesignMetrics.spacing.s) {
      if backends.isEmpty {
        Text("No backends configured")
          .pinaxSecondary()
          .padding(DesignMetrics.spacing.xs)
      } else {
        Text("Buckets")
          .pinaxCaption()
          .padding(.horizontal, DesignMetrics.spacing.xs)
        ScrollView {
          LazyVStack(alignment: .leading, spacing: DesignMetrics.projectPicker.stackSpacing) {
            ForEach(backends, id: \.slug) { backend in
              let isCurrent = backend.slug == selectedSlug
              let highlighted = hoveredSlug == backend.slug || isCurrent
              Button {
                choose(backend.slug)
              } label: {
                HStack(spacing: DesignMetrics.spacing.s) {
                  SidebarEntryIcon(systemImage: "externaldrive.fill", tint: .backendRoot)
                  VStack(alignment: .leading, spacing: 1) {
                    Text(backend.slug)
                      .pinaxBody()
                      .lineLimit(1)
                    if !backend.bucket.isEmpty {
                      Text(backend.bucket)
                        .pinaxSecondary()
                        .lineLimit(1)
                    }
                  }
                  Spacer(minLength: 0)
                  if isCurrent {
                    Image(systemName: "checkmark")
                      .pinaxGlyph(11, weight: .semibold)
                      .foregroundStyle(.secondary)
                  }
                }
                .modifier(ProjectPickerRowChrome(isHighlighted: highlighted))
              }
              .buttonStyle(.plain)
              .onHover { hovering in
                hoveredSlug = hovering ? backend.slug : (hoveredSlug == backend.slug ? nil : hoveredSlug)
              }
            }
          }
        }
        .frame(maxHeight: DesignMetrics.projectPicker.listMaxHeight)
        .fixedSize(horizontal: false, vertical: true)
      }
    }
    .padding(DesignMetrics.spacing.m)
    .frame(width: DesignMetrics.projectPicker.width)
  }
}
