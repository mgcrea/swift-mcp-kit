import Observation
import SwiftUI
import Testing

@testable import MCPKitAssistant

/// The toolbar's two toggles over one column.
@MainActor
@Suite("The side column's toggles")
struct AssistantSideColumnTests {
  @MainActor @Observable final class Column {
    var isPresented: Bool
    var pane: AssistantSideColumnPane

    init(isPresented: Bool, pane: AssistantSideColumnPane) {
      self.isPresented = isPresented
      self.pane = pane
    }

    func toggle(_ pane: AssistantSideColumnPane) -> Binding<Bool> {
      let column = Bindable(self)
      return pane.isShown(column: column.isPresented, pane: column.pane)
    }
  }

  @Test("At most one is on, and neither while the column is away")
  func exclusive() {
    let column = Column(isPresented: true, pane: .inspector)
    #expect(column.toggle(.inspector).wrappedValue)
    #expect(!column.toggle(.assistant).wrappedValue)
    column.isPresented = false
    #expect(!column.toggle(.inspector).wrappedValue)
  }

  @Test("Turning one on trades the pane in place, or brings the column out on it")
  func on() {
    let column = Column(isPresented: true, pane: .inspector)
    column.toggle(.assistant).wrappedValue = true
    #expect(column.isPresented && column.pane == .assistant)
    column.isPresented = false
    column.toggle(.inspector).wrappedValue = true
    #expect(column.isPresented && column.pane == .inspector)
  }

  @Test("Turning one off puts the column away and keeps its pane, and never the other's")
  func off() {
    let column = Column(isPresented: true, pane: .assistant)
    column.toggle(.inspector).wrappedValue = false
    #expect(column.isPresented)
    column.toggle(.assistant).wrappedValue = false
    #expect(!column.isPresented && column.pane == .assistant)
  }
}
