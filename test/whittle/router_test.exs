defmodule Whittle.RouterTest do
  use ExUnit.Case
  alias Whittle.Router

  @known [
    {"count the rows in users.json", "json"},
    {"print names from people.json", "json"},
    {"filter orders.json by price", "json"},
    {"undo my last git commit", "git"},
    {"push this git branch", "git"},
    {"show the git log", "git"},
    {"write a poem", nil},
    {"explain monads", nil},
    {"plan a holiday", nil}
  ]

  defp pick(request), do: Router.build(@known) |> Router.pick(request) |> elem(0)

  test "picks the model that handles requests like this" do
    assert pick("print the rows in orders.json") == "json"
    assert pick("undo the git push") == "git"
  end

  test "picks none when nothing is close" do
    assert pick("write a poem about a holiday") == nil
    assert pick("zzz") == nil
    assert pick("") == nil
  end

  test "works with no models" do
    assert Router.build([]) |> Router.pick("hello") == {nil, []}
  end

  test "routes by what a request is about, not the data itself" do
    assert Router.text("count them", "users.json contains: [{\"secret\": 1}]") == "count them users.json"
  end
end
