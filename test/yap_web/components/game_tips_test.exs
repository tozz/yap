defmodule YapWeb.GameTipsTest do
  use ExUnit.Case, async: true

  alias YapWeb.GameTips

  test "inline hints preserve punctuation and escape both the surrounding text and the hint" do
    names = %{"Tornado" => "Storm <skill>", "Tornado Shot" => ~s(Uses a "bow")}
    text = "Trigger Tornado Shot, then Tornado. Tornadoes <span>."
    html = GameTips.inline(text, names) |> render()

    assert html ==
             ~s(Trigger <span data-game-tip="Uses a &quot;bow&quot;">Tornado Shot</span>, then ) <>
               ~s(<span data-game-tip="Storm &lt;skill&gt;">Tornado</span>. Tornadoes &lt;span&gt;.)
  end

  test "lists keep separators outside hints and preserve labels with no description" do
    html = GameTips.labels([{"First", "A"}, {"Second", nil}, {"Third", "C"}]) |> render()

    assert html == ~s(<span data-game-tip="A">First</span>, Second, <span data-game-tip="C">Third</span>)
  end

  defp render(content), do: content |> Phoenix.HTML.html_escape() |> Phoenix.HTML.safe_to_string()
end
