defmodule Whittle.JqTest do
  use ExUnit.Case
  alias Whittle.Jq

  @issues JSON.encode!(%{
            data: %{
              issues: %{
                nodes: [
                  %{
                    id: "A-1",
                    title: "Login fails",
                    state: %{name: "Todo"},
                    assignee: %{displayName: "ana"},
                    priority: 2,
                    dueDate: "2026-12-01",
                    createdAt: "2026-11-01T10:00:00Z",
                    labels: [%{name: "bug"}],
                    archived: false
                  },
                  %{
                    id: "A-2",
                    title: "Slow page",
                    state: %{name: "In Progress"},
                    assignee: %{displayName: "bo"},
                    priority: 1,
                    dueDate: nil,
                    createdAt: "2026-12-11T10:00:00Z",
                    labels: [%{name: "speed"}, %{name: "bug"}],
                    archived: true
                  },
                  %{
                    id: "A-3",
                    title: "Add dark mode",
                    state: %{name: "Todo"},
                    assignee: nil,
                    priority: 3,
                    dueDate: "2027-01-05",
                    createdAt: "2026-12-05T10:00:00Z",
                    labels: [],
                    archived: false
                  }
                ]
              }
            }
          })
  @shop JSON.encode!([
          %{id: 1, name: "tea", price: 3.5, stock: 40, category: "drink", "in-stock": true},
          %{id: 2, name: "mug", price: 9, stock: 0, category: "kitchen", "in-stock": false},
          %{id: 3, name: "coffee", price: 6, stock: 12, category: "drink", "in-stock": true}
        ])
  @repo JSON.encode!(%{
          full_name: "acme/web",
          stargazers_count: 24000,
          forks_count: 34,
          language: "Elixir",
          license: %{name: "Apache 2.0"},
          default_branch: "main"
        })

  defp run(program, args), do: System.cmd(program, args, stderr_to_stdout: true)

  defp ask(request, json) do
    assert {:ok, _filter, out} = Jq.ask(request, json, &run/2, fn _, _ -> "none" end)
    out = JSON.decode!(out)
    # Which of the things it found, for short.
    with [%{"title" => _} | _] <- out, do: Enum.map(out, & &1["title"])
  end

  test "a yes-or-no field is meant by its plural too" do
    assert {:ok, _, "1"} = Jq.ask("how many admins", ~s([{"name": "a", "admin": true}, {"name": "b", "admin": false}]), &run/2)
  end

  test "picks rows, counts and adds up" do
    for {request, want} <- [
          {"how many issues", 3},
          {"how many todo issues", 2},
          {"how many are not archived", 2},
          {"how many without a due date", 1},
          {"titles of todo issues", ["Login fails", "Add dark mode"]},
          {"titles assigned to ana", ["Login fails"]},
          {"unassigned issues", ["Add dark mode"]},
          {"titles with the bug label", ["Login fails", "Slow page"]},
          {"titles containing dark", ["Add dark mode"]},
          {"issues that are not todo", ["Slow page"]},
          {"titles sorted by priority", ["Slow page", "Login fails", "Add dark mode"]},
          {"title and state, newest first", ["Slow page", "Add dark mode", "Login fails"]},
          {"oldest issue", ["Login fails"]},
          {"newest 2 issues", ["Slow page", "Add dark mode"]},
          {"issues since 2026-12-01", ["Slow page", "Add dark mode"]},
          {"unique labels", ["bug", "speed"]},
          {"count by state", [%{"state" => "Todo", "count" => 2}, %{"state" => "In Progress", "count" => 1}]}
        ],
        do: assert({request, ask(request, @issues)} == {request, want})

    for {request, want} <- [
          {"total stock", 52},
          {"average price of drinks", 4.75},
          {"max price", 9},
          {"names with price over 5", [%{"name" => "mug"}, %{"name" => "coffee"}]},
          {"names not in stock", [%{"name" => "mug"}]},
          {"names and prices of things in the kitchen", [%{"name" => "mug", "price" => 9}]},
          {"name with the highest price", [%{"name" => "mug", "price" => 9}]},
          {"names of drinks cheapest first", [%{"name" => "tea", "price" => 3.5}, %{"name" => "coffee", "price" => 6}]},
          {"average price by category", [%{"category" => "kitchen", "price" => 9}, %{"category" => "drink", "price" => 4.75}]},
          {"unique categories", ["drink", "kitchen"]},
          {"first 2 names", [%{"name" => "tea"}, %{"name" => "mug"}]}
        ],
        do: assert({request, ask(request, @shop)} == {request, want})

    for {request, want} <- [
          {"how many stars", 24000},
          {"what licence", "Apache 2.0"},
          {"default branch", "main"},
          {"stars and forks", %{"stargazers_count" => 24000, "forks_count" => 34}}
        ],
        do: assert({request, ask(request, @repo)} == {request, want})
  end

  test "the model only ever names a field" do
    assert {:ok, ".language"} = Jq.build("what's it made of", @repo, fn _, _ -> "language" end)
    assert {:ok, "."} = Jq.build("what's it made of", @repo, fn _, _ -> "env.HOME" end)
  end

  test "values from the JSON can't become part of the filter" do
    json = JSON.encode!([%{"name" => "x\\(env)\" | halt", ~s(a"] | env) => 1}, %{"name" => "y"}])

    for request <- ["names called x", ~s(how many containing "\\(env\)"), "name x env halt"],
        do: assert({:ok, _, _} = Jq.ask(request, json, &run/2, fn _, _ -> "none" end))

    refute File.ls!(Path.join(Whittle.Models.home(), "tmp")) |> Enum.any?(&String.ends_with?(&1, ".json"))
  end

  test "filters from others that reach further are refused" do
    for f <- ["env", "$ENV.HOME", "input", "[inputs]", ~s(import "x" as x; .), ". | halt", "input_filename", ~s(include "x"; .)],
        do: refute(Jq.safe?(f), f)

    for f <- [".data.issues.nodes", "[.[] | {environment, inputted}]", ".input", "map(select(.env == 1))"],
        do: assert(Jq.safe?(f), f)
  end

  test "says so when it isn't JSON" do
    assert {:error, "That isn't JSON."} = Jq.ask("how many", "<html>", &run/2)
  end
end
