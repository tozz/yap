defmodule YapWeb.CoreComponentsTest do
  @moduledoc """
  Covers the contracts that are easy to break silently — the ones where a
  component still renders, so nothing fails, but the output no longer means
  what it should: ARIA values that stop matching, describedby that points at
  nothing, and the dialog's three-state `open`.
  """
  use ExUnit.Case, async: true

  import Phoenix.Component, only: [to_form: 1]
  import Phoenix.LiveViewTest, only: [render_component: 2]

  alias YapWeb.CoreComponents

  # LazyHTML.query/2 searches descendants; filter/2 only matches top-level nodes.
  defp doc(html), do: LazyHTML.from_fragment(html)
  defp render(fun, assigns), do: fun |> render_component(assigns) |> doc()
  defp count(doc, selector), do: doc |> LazyHTML.query(selector) |> Enum.count()
  defp attr(doc, selector, name), do: doc |> LazyHTML.query(selector) |> LazyHTML.attribute(name) |> List.first()
  defp text(doc, selector), do: doc |> LazyHTML.query(selector) |> LazyHTML.text() |> String.trim()

  describe "input/1 labelling" do
    test "associates the label with the input" do
      doc = render(&CoreComponents.input/1, %{name: "user[email]", id: "user_email", label: "Email", value: ""})

      assert attr(doc, "label", "for") == "user_email"
      assert attr(doc, "input", "id") == "user_email"
    end

    test "derives an id from the name so the label is never orphaned" do
      doc = render(&CoreComponents.input/1, %{name: "demo[nested][thing]", label: "Thing", value: ""})

      assert attr(doc, "input", "id") == "demo_nested_thing"
      assert attr(doc, "label", "for") == "demo_nested_thing"
    end
  end

  describe "input/1 aria-invalid" do
    test "is absent when the field is valid" do
      doc = render(&CoreComponents.input/1, %{name: "a", label: "A", value: ""})

      assert attr(doc, "input", "aria-invalid") == nil
    end

    test "is the string \"true\" when the field has errors" do
      doc = render(&CoreComponents.input/1, %{name: "a", label: "A", value: "", errors: ["is bad"]})

      assert attr(doc, "input", "aria-invalid") == "true"
    end

    # Regression: this clause used to render `aria-invalid={@invalid?}`, which
    # HEEx emits as a bare attribute. Assistive tech maps that to *false*, and
    # the [aria-invalid="true"] CSS never matched it.
    test "select renders the string \"true\", never a bare attribute" do
      doc =
        render(&CoreComponents.input/1, %{
          name: "a",
          label: "A",
          type: "select",
          value: "",
          options: [{"One", "1"}],
          errors: ["is bad"]
        })

      assert attr(doc, "select", "aria-invalid") == "true"
    end

    test "every input type agrees on the aria-invalid representation" do
      for type <- ~w(text email password textarea select checkbox) do
        assigns = %{name: "a", label: "A", type: type, value: "", errors: ["is bad"], options: [{"One", "1"}]}
        doc = render(&CoreComponents.input/1, assigns)

        assert attr(doc, "[aria-invalid]", "aria-invalid") == "true", "#{type} did not render aria-invalid=\"true\""
      end
    end
  end

  describe "input/1 aria-describedby" do
    test "is absent when there is nothing to describe" do
      doc = render(&CoreComponents.input/1, %{name: "a", label: "A", value: ""})

      assert attr(doc, "input", "aria-describedby") == nil
    end

    test "points at the description, which exists" do
      doc = render(&CoreComponents.input/1, %{name: "a", label: "A", value: "", description: "Helpful"})

      described_by = attr(doc, "input", "aria-describedby")

      assert described_by == "a-description"
      assert count(doc, "##{described_by}") == 1
      assert text(doc, "##{described_by}") == "Helpful"
    end

    test "points at the errors, which exist" do
      doc = render(&CoreComponents.input/1, %{name: "a", label: "A", value: "", errors: ["is bad"]})

      described_by = attr(doc, "input", "aria-describedby")

      assert described_by == "a-errors"
      assert count(doc, "##{described_by}") == 1
      assert text(doc, ".error-message") == "is bad"
    end

    test "lists errors before the description, and every id resolves" do
      doc =
        render(&CoreComponents.input/1, %{
          name: "a",
          label: "A",
          value: "",
          description: "Helpful",
          errors: ["is bad"]
        })

      ids = doc |> attr("input", "aria-describedby") |> String.split(" ")

      assert ids == ["a-errors", "a-description"]

      for id <- ids do
        assert count(doc, "##{id}") == 1, "aria-describedby points at ##{id}, which does not exist"
      end
    end
  end

  describe "input/1 checkbox" do
    test "emits an unchecked companion so a cleared box still posts a value" do
      doc = render(&CoreComponents.input/1, %{name: "agree", label: "Agree", type: "checkbox", value: false})

      assert attr(doc, ~s(input[type="hidden"]), "value") == "false"
      assert attr(doc, ~s(input[type="hidden"]), "name") == "agree"
      assert attr(doc, ~s(input[type="checkbox"]), "value") == "true"
    end
  end

  describe "input/1 LiveView uploads" do
    test "keeps upload identity, labels, descriptions and errors connected" do
      upload = %Phoenix.LiveView.UploadConfig{
        name: :avatar,
        ref: "phx-avatar",
        accept: ".png",
        max_entries: 2
      }

      doc =
        render(&CoreComponents.input/1, %{
          type: "file",
          upload: upload,
          id: "custom-id",
          label: "Avatar",
          description: "Choose PNG images",
          errors: ["Too large"],
          rest: %{disabled: true}
        })

      assert attr(doc, "input", "id") == upload.ref
      assert attr(doc, "label", "for") == upload.ref
      assert attr(doc, "input", "data-phx-upload-ref") == upload.ref
      assert attr(doc, "input", "aria-invalid") == "true"
      assert attr(doc, "input", "aria-describedby") == "phx-avatar-errors phx-avatar-description"
      assert count(doc, "#phx-avatar-description") == 1
      assert count(doc, "#phx-avatar-errors") == 1
      assert count(doc, "input[multiple][disabled][accept='.png']") == 1
    end
  end

  describe "input/1 with a form field" do
    test "hides errors until the field has actually been used" do
      untouched = changeset_form(%{})
      touched = changeset_form(%{"email" => ""})

      # The changeset is invalid either way …
      assert untouched[:email].errors != []
      assert touched[:email].errors != []

      # … but only the touched one should show the error to the user.
      assert count(render(&CoreComponents.input/1, %{field: untouched[:email], label: "Email"}), ".error-message") == 0
      assert count(render(&CoreComponents.input/1, %{field: touched[:email], label: "Email"}), ".error-message") == 1
    end

    defp changeset_form(params) do
      %Yap.Users.User{}
      |> Ecto.Changeset.cast(params, [:email])
      |> Ecto.Changeset.validate_required([:email])
      |> Map.put(:action, :validate)
      |> to_form()
    end
  end

  describe "dialog/1 open state" do
    # The hook reads three states off data-open: "true", "false", and absent.
    # Absent means "the server is not managing this dialog", which is what
    # stops a patch closing a client-opened dialog.
    test "omitting open renders no data-open, marking it client-owned" do
      doc = render(&CoreComponents.dialog/1, %{id: "d", inner_block: slot("hi")})

      assert attr(doc, "dialog", "data-open") == nil
    end

    test "open={true} renders the string \"true\"" do
      doc = render(&CoreComponents.dialog/1, %{id: "d", open: true, on_close: close_js(), inner_block: slot("hi")})

      assert attr(doc, "dialog", "data-open") == "true"
    end

    test "open={false} renders the string \"false\", not an absent attribute" do
      doc = render(&CoreComponents.dialog/1, %{id: "d", open: false, on_close: close_js(), inner_block: slot("hi")})

      assert attr(doc, "dialog", "data-open") == "false"
    end
  end

  describe "dialog/1 on_close" do
    test "raises when a server-driven dialog has no on_close" do
      # Without it the closing action never reaches the server, the assign
      # stays true, and the dialog can never be reopened.
      assert_raise ArgumentError, ~r/no :on_close/, fn ->
        render_component(&CoreComponents.dialog/1, %{id: "d", open: true, inner_block: slot("hi")})
      end
    end

    test "does not raise for a client-owned dialog" do
      doc = render(&CoreComponents.dialog/1, %{id: "d", inner_block: slot("hi")})

      assert count(doc, "dialog") == 1
    end
  end

  describe "dialog/1 labelling" do
    test "labels the dialog by its title" do
      doc = render(&CoreComponents.dialog/1, %{id: "d", title: slot("Settings"), inner_block: slot("hi")})

      labelled_by = attr(doc, "dialog", "aria-labelledby")

      assert labelled_by == "d-title"
      assert text(doc, "##{labelled_by}") == "Settings"
    end

    test "omits aria-labelledby when there is no title to point at" do
      doc = render(&CoreComponents.dialog/1, %{id: "d", inner_block: slot("hi")})

      assert attr(doc, "dialog", "aria-labelledby") == nil
    end

    test "uses an accessible label and renders actions when there is no visible title" do
      doc =
        render(&CoreComponents.dialog/1, %{
          id: "d",
          label: "Menu",
          actions: slot("Theme"),
          inner_block: slot("hi")
        })

      assert attr(doc, "dialog", "aria-label") == "Menu"
      assert attr(doc, "dialog", "aria-labelledby") == nil
      assert text(doc, ".dialog-header > .actions") == "Theme"
      assert count(doc, ".dialog-title") == 0
    end

    test "opts into light-dismiss without changing the default dialog policy" do
      light_dismiss =
        render(&CoreComponents.dialog/1, %{
          id: "light-dismiss",
          light_dismiss: true,
          inner_block: slot("hi")
        })

      default = render(&CoreComponents.dialog/1, %{id: "default", inner_block: slot("hi")})

      assert attr(light_dismiss, "dialog", "closedby") == "any"
      assert attr(default, "dialog", "closedby") == nil
    end

    test "applies the size to the panel" do
      doc = render(&CoreComponents.dialog/1, %{id: "d", size: "lg", inner_block: slot("hi")})

      assert count(doc, ".dialog-panel.lg") == 1
    end

    test "accepts an additional dialog class" do
      doc = render(&CoreComponents.dialog/1, %{id: "d", class: "custom-dialog", inner_block: slot("hi")})

      assert count(doc, "dialog.dialog.custom-dialog") == 1
    end
  end

  describe "breadcrumb/1" do
    test "renders the current page as the heading" do
      doc = render(&CoreComponents.breadcrumb/1, %{crumb: [crumb("Listings", "/listings"), crumb("Oak Cabin")]})

      assert text(doc, "h1.title") == "Oak Cabin"
    end

    # Regression: back used to resolve to the *last* crumb carrying a path,
    # which is the current page when that page has one.
    test "back points at the parent, never at the current page" do
      crumbs = [crumb("Listings", "/listings"), crumb("Oak Cabin", "/listings/1")]
      doc = render(&CoreComponents.breadcrumb/1, %{crumb: crumbs})

      assert attr(doc, "a.back", "href") == "/listings"
    end

    test "skips ancestors that have no path" do
      crumbs = [crumb("Home", "/"), crumb("Section"), crumb("Current", "/current")]
      doc = render(&CoreComponents.breadcrumb/1, %{crumb: crumbs})

      assert attr(doc, "a.back", "href") == "/"
    end

    test "renders no back link when there is no ancestor" do
      doc = render(&CoreComponents.breadcrumb/1, %{crumb: [crumb("Only", "/only")]})

      assert count(doc, "a.back") == 0
    end

    test "links ancestors that have a path and renders the rest as text" do
      crumbs = [crumb("Listings", "/listings"), crumb("Section"), crumb("Current")]
      doc = render(&CoreComponents.breadcrumb/1, %{crumb: crumbs})

      assert attr(doc, "a.link", "href") == "/listings"
      assert text(doc, ".text") == "Section"
    end
  end

  defp slot(content), do: [%{__slot__: :inner_block, inner_block: fn _, _ -> content end}]

  defp crumb(label, navigate \\ nil) do
    base = %{__slot__: :crumb, inner_block: fn _, _ -> label end}
    if navigate, do: Map.put(base, :navigate, navigate), else: base
  end

  defp close_js, do: Phoenix.LiveView.JS.push("close")
end
