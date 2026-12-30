defmodule Whittle.ACP.OpenTest do
  use ExUnit.Case, async: true
  alias Whittle.ACP.Open

  @cwd "/p/site"

  defp user(t), do: %{role: "user", content: t}
  defp said(t), do: %{role: "assistant", content: t}

  defp wrote(path),
    do: %{
      role: "assistant",
      content: "",
      tool_calls: [
        %{id: "1", type: "function", function: %{name: "write_file", arguments: JSON.encode!(%{path: path, content: "x"})}}
      ]
    }

  defp made(name \\ "projects.html"),
    do: [[user("make a page"), said("Done: **`#{@cwd}/#{name}`** (99 projects)\n\nJust open `#{name}`.")]]

  test "asked in many ways, it's the page made in the chat" do
    for request <- [
          "when done open the report as an HTML page for me to review what we have",
          "open the report",
          "open it",
          "Open it!",
          "open that",
          "open up the page please",
          "open the file",
          "open the html",
          "open the HTML file in my browser",
          "open the new page in the browser",
          "can you open the report for me?",
          "could you please open the page now",
          "ok now open it",
          "great, open the page",
          "show me the page",
          "show me the report again",
          "show me it",
          "let me see the page",
          "let's see the report",
          "i want to see the web page",
          "pull up the dashboard",
          "bring up the website",
          "once it's done, open it so I can review it",
          "when you're finished open the page so that we can check what we've got so far",
          "open the report when it's ready",
          "open the projects page",
          "open the final report",
          "preview the page",
          "then open it for me to look at"
        ],
        do: assert({request, Open.file(request, made(), @cwd)} == {request, "/p/site/projects.html"})
  end

  test "one that's named is that one, whatever was said before" do
    for {request, file} <- [
          {"open projects.html", "/p/site/projects.html"},
          {"open docs/plan.pdf please", "/p/site/docs/plan.pdf"},
          {"open ./out/chart.PNG", "/p/site/out/chart.PNG"},
          {"show me /p/site/a.jpg", "/p/site/a.jpg"},
          {"open `my report.html` in the browser", "/p/site/my report.html"},
          {"open the file report-v1.2.html", "/p/site/report-v1.2.html"},
          {"open the page index.html", "/p/site/index.html"}
        ],
        do: assert({request, Open.file(request, [], @cwd)} == {request, file})
  end

  test "anything more, or anything else, is left for a model" do
    for request <- [
          "open the report and fix the title",
          "don't open the report",
          "open the report in chrome",
          "make the report an html page",
          "open a pull request",
          "open the door",
          "open an issue about the page",
          "open Safari",
          "open run.sh",
          "open build.command",
          "open the app",
          "open the settings page",
          "open the report as a pdf",
          "open the picture",
          "show me the code",
          "show me what we have",
          "what does the page say",
          "how do I open the page",
          "why won't the page open",
          "open https://example.com/a.html",
          "open a.html and b.html",
          "summarise projects.html",
          "is it open"
        ],
        do: assert({request, Open.file(request, made(), @cwd)} == {request, nil})
  end

  test "the last made is meant, of the kind that's asked for, and with two it isn't guessed" do
    turns =
      made("old.html") ++
        [[user("a chart"), wrote("/p/site/out/chart.png"), said("Drawn.")]] ++ [[user("thanks"), said("Any time.")]]

    assert Open.file("open it", turns, @cwd) == "/p/site/out/chart.png"
    assert Open.file("open the picture", turns, @cwd) == "/p/site/out/chart.png"
    assert Open.file("open the page", turns, @cwd) == "/p/site/old.html"
    assert Open.file("open the pdf", turns, @cwd) == nil

    two = [[user("two"), said("Wrote `a.html` and `b.html`.")]]
    assert Open.file("open it", two, @cwd) == nil
    assert Open.file("open it", [], @cwd) == nil

    # The same file, said two ways, is one.
    assert Open.file("open it", [[wrote("/p/site/out/index.html"), said("Open index.html.")]], @cwd) == "/p/site/out/index.html"
  end

  test "what a command printed, and web addresses, aren't what was made, and a kept chat reads the same" do
    turns = [[%{role: "tool", content: "a.html\nb.html"}, said("See https://x.example/c.html for more.")]]
    assert Open.file("open it", turns, @cwd) == nil
    assert Open.file("open the report", JSON.decode!(JSON.encode!(made())), @cwd) == "/p/site/projects.html"
    kept = JSON.decode!(JSON.encode!([[wrote("r.pdf")]]))
    assert Open.file("open the report", kept, @cwd) == "/p/site/r.pdf"
  end
end
