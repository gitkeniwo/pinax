import CoreGraphics

// The inspector's numbers.

extension DesignMetrics.inspector {
  /// The preview: never shorter than the canvas's 160 pt box, still capped by
  /// `previewMaxHeight`; corner 8 with a 0.5 pt hairline border.
  public static let previewMinHeight: CGFloat = 160
  public static let previewRadius: CGFloat = 8
  public static let previewRingWidth: CGFloat = 0.5
  /// The gap between the preview thumbnail and the S4 quiet metadata row.
  public static let heroSpacing: CGFloat = DesignMetrics.spacing.s
  /// Optical horizontal inset for the S4 metadata row under the 8 pt radius preview.
  public static let metaHorizontalInset: CGFloat = 1
  /// The vertical gap between sections in the inspector column (`14 pt`).
  public static let bandSpacing: CGFloat = 14
}

extension DesignMetrics {
  /// The inspector's header: a 28 pt format square, the
  /// name over "date · kind", the collapse button at the far right.
  public enum inspectorHeader {
    /// Canvas 9: the s rung.
    public static let spacing: CGFloat = DesignMetrics.spacing.s
    /// The title over its subtitle: flush, as the canvas's column.
    public static let titleSpacing: CGFloat = DesignMetrics.spacing.none
    /// The title item's width in the toolbar's inspector section.
    public static let width: CGFloat = 220
    /// From the column's leading edge, aligned flush with preview and cards (`16 pt`).
    public static let leadingInset: CGFloat = 16
  }

  /// Scheme B collapsible section + floating grouped card.
  public enum inspectorCard {
    public static let headerHorizontalPadding: CGFloat = 3
    public static let headerSpacing: CGFloat = 5
    public static let headerTitleSpacing: CGFloat = 6
    public static let chevron: CGFloat = 10
    public static let countHorizontalPadding: CGFloat = 5.5
    public static let countVerticalPadding: CGFloat = 1
    public static let radius: CGFloat = DesignMetrics.radius.panel
    public static let ringWidth: CGFloat = 0.5
    public static let focusedRingWidth: CGFloat = 1
    public static let dividerHeight: CGFloat = 0.5
    public static let dividerLeadingInset: CGFloat = 11
    public static let rowHorizontalPadding: CGFloat = 11
    public static let rowVerticalPadding: CGFloat = 9
    public static let noteHorizontalPadding: CGFloat = 10
    public static let noteVerticalPadding: CGFloat = 8
  }

  /// Source row inside Source & Link card: 16×16 corner 4 icon square + 7 pt gap.
  public enum inspectorSource {
    public static let squareSide: CGFloat = 16
    public static let squareRadius: CGFloat = 4
    public static let squareGlyph: CGFloat = 9.5
    public static let spacing: CGFloat = 7
  }

  /// The two restrained stat pills under the preview (S3: 26 pt high, corner 6,
  /// 110 pt size pill + flexible dimensions pill, 6 pt apart).
  public enum inspectorStats {
    public static let spacing: CGFloat = 6
    public static let dimensionsShare: CGFloat = 1.35
    public static let sizeWidth: CGFloat = 110
    public static let height: CGFloat = 26
    public static let radius: CGFloat = 6
    public static let ringWidth: CGFloat = 0.5
    public static let itemSpacing: CGFloat = 5
    public static let icon: CGFloat = 12
  }

  /// A band's two-column rows (retained for ExternalsInspector).
  public enum inspectorFields {
    public static let keyWidth: CGFloat = 48
    public static let columnSpacing: CGFloat = DesignMetrics.spacing.s
    /// Canvas 7: the s rung.
    public static let rowSpacing: CGFloat = DesignMetrics.spacing.s
    public static let topPadding: CGFloat = DesignMetrics.spacing.s
    public static let horizontalPadding: CGFloat = 2
    /// The link's name over its "host › path": flush (`line-height:1.25`).
    public static let linkLineSpacing: CGFloat = DesignMetrics.spacing.none
    /// Source's colour square before its sentence.
    public static let sourceSpacing: CGFloat = DesignMetrics.spacing.xs
  }

  /// The link row's action bar: split primary copy button + Download & Open buttons.
  public enum inspectorLink {
    public static let blockSpacing: CGFloat = DesignMetrics.spacing.s
    public static let actionHeight: CGFloat = 24
    public static let actionRadius: CGFloat = 6
    public static let actionRingWidth: CGFloat = 0.5
    public static let splitMainHorizontalPadding: CGFloat = 8
    public static let splitMainSpacing: CGFloat = 5
    public static let splitDropHorizontalPadding: CGFloat = 5
    public static let splitDividerWidth: CGFloat = 0.5
    public static let splitDividerHeight: CGFloat = 13
    public static let iconButtonWidth: CGFloat = 26
    public static let iconButtonSpacing: CGFloat = 4
    public static let popupHeight: CGFloat = 22
    public static let popupRadius: CGFloat = 6
    public static let popupHorizontalPadding: CGFloat = DesignMetrics.spacing.s
    public static let popupChevron: CGFloat = 10
    public static let popupSpacing: CGFloat = 3
  }

  /// Projects rows: 20×20 letter square, name, 6 pt live dot and native small switch.
  public enum inspectorProjects {
    public static let spacing: CGFloat = DesignMetrics.spacing.s
    public static let liveDot: CGFloat = 6
    public static let liveSpacing: CGFloat = DesignMetrics.spacing.xs
  }

  /// Labels: 24×20 favorite button, then seven seamless equal segments, 19 high, corner 6.
  public enum labelBand {
    public static let height: CGFloat = 19
    public static let radius: CGFloat = 6
    public static let ringWidth: CGFloat = 0.5
    public static let dimmedOpacity: Double = 0.35
    public static let check: CGFloat = 11
    public static let heart: CGFloat = 12
    public static let favWidth: CGFloat = 24
    public static let favHeight: CGFloat = 20
    public static let favRadius: CGFloat = 5
    public static let spacing: CGFloat = DesignMetrics.spacing.s
  }

  /// Identity card rows: Key & SHA-256 with unified 20×18 copy buttons.
  public enum inspectorIdentity {
    public static let headerSpacing: CGFloat = 3
    public static let copyWidth: CGFloat = 20
    public static let copyHeight: CGFloat = 18
    public static let copyRadius: CGFloat = 4
    public static let copyGlyph: CGFloat = 10.5
  }
}

extension DesignMetrics {
  /// The inspector's text fields: recessed Tag Composer (24 high, corner 6, 0.5 pt border).
  public enum inspectorField {
    public static let radius: CGFloat = 6
    public static let lineWidth: CGFloat = 0.5
    public static let focusedLineWidth: CGFloat = 1
    public static let noteHeight: CGFloat = 26
    public static let notePadding: CGFloat = DesignMetrics.spacing.s
    public static let noteVerticalPadding: CGFloat = DesignMetrics.spacing.xs
    public static let tagHeight: CGFloat = 24
    public static let tagPadding: CGFloat = 8
    public static let tagIconSpacing: CGFloat = 5
    public static let tagIcon: CGFloat = 10
  }

  /// A project's membership switch (retained for compatibility).
  public enum membershipSwitch {
    public static let width: CGFloat = 34
    public static let height: CGFloat = 18
    public static let radius: CGFloat = 5
    public static let check: CGFloat = 11
    public static let checkInset: CGFloat = 5
  }

  /// Used In's rows: 8 between the leading 13 pt document glyph and the two-line text.
  public enum inspectorUsedIn {
    public static let spacing: CGFloat = DesignMetrics.spacing.s
    public static let glyph: CGFloat = 13
  }
}
