import Foundation

// `ServeIt mcp` is what Claude runs. It passes requests on to the app, opening it if needed.
if CommandLine.arguments.dropFirst().first == "mcp" {
    ControlHandler.runMCP()
} else {
    ServeItApp.main()
}
