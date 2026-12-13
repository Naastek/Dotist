import AppKit
import DotistCore

struct TaskListRowFrame: Equatable {
    let task: DotistTask
    var frame: CGRect
    var sub = false
    var allTasks = false
    var hideDue = false
    var region = ""
    var date: String? = nil
    var depth = 0
    var context = false
    var previous: String? = nil
    var next: String? = nil
}

struct TaskListGroupFrame: Equatable {
    let id: String
    let region: String
    let frame: CGRect
    var date: String? = nil
}
