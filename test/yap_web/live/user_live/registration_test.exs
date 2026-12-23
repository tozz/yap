defmodule YapWeb.UserLive.RegistrationTest do
  use YapWeb.ConnCase, async: true

  import Phoenix.LiveViewTest
  import Yap.UsersFixtures

  describe "Registration page" do
    test "renders registration page", %{conn: conn} do
      {:ok, _lv, html} = live(conn, ~p"/users/register")

      assert html =~ "Register"
      assert html =~ "Log in"
    end

    test "redirects if already logged in", %{conn: conn} do
      result =
        conn
        |> log_in_user(user_fixture())
        |> live(~p"/users/register")
        |> follow_redirect(conn, ~p"/")

      assert {:ok, _conn} = result
    end

    test "renders errors for invalid data", %{conn: conn} do
      {:ok, lv, _html} = live(conn, ~p"/users/register")

      result =
        lv
        |> element("#registration_form")
        |> render_change(user: %{"email" => "with spaces"})

      assert result =~ "Register"
      assert result =~ "must have the @ sign and no spaces"
    end
  end

  describe "register user" do
    test "gives new, pending, and confirmed addresses the same response", %{conn: conn} do
      email = unique_user_email()
      user = user_fixture()

      for {submitted, recipient, subject} <- [
            {email, email, "Confirmation instructions"},
            {String.upcase(email), email, "Confirmation instructions"},
            {String.upcase(user.email), user.email, "Log in instructions"}
          ] do
        {:ok, view, _html} = live(conn, ~p"/users/register")
        form = form(view, "#registration_form", user: %{email: submitted})

        {:ok, login, _html} = form |> render_submit() |> follow_redirect(conn, ~p"/users/log-in")
        assert has_element?(login, ".phoenix-flash .message", "Check your email for a link to continue.")
        assert_receive {:email, %{subject: ^subject, to: [{_, ^recipient}]}}, 1000
      end

      refute Yap.Users.get_user_by_email(email).confirmed_at
      assert Yap.Users.get_user_by_email(user.email).id == user.id
    end
  end

  describe "registration navigation" do
    test "redirects to login page when the Log in button is clicked", %{conn: conn} do
      {:ok, lv, _html} = live(conn, ~p"/users/register")

      {:ok, _login_live, login_html} =
        lv
        |> element("main a", "Log in")
        |> render_click()
        |> follow_redirect(conn, ~p"/users/log-in")

      assert login_html =~ "Log in"
    end
  end
end
