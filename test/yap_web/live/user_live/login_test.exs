defmodule YapWeb.UserLive.LoginTest do
  use YapWeb.ConnCase, async: true

  import Phoenix.LiveViewTest
  import Yap.UsersFixtures

  describe "login page" do
    test "renders login page", %{conn: conn} do
      {:ok, lv, _html} = live(conn, ~p"/users/log-in")

      assert has_element?(lv, ".app.yap #account-title", "Log in")
      assert has_element?(lv, "#method-email[aria-pressed=true][aria-controls=login_form_magic]")
      assert has_element?(lv, "#method-password[aria-pressed=false][aria-controls=login_form_password]")
      refute has_element?(lv, "#planner-login")
      assert has_element?(lv, "#login_form_password button[name='user[remember_me]'][value=false]", "only this time")
      assert has_element?(lv, "main a[href='/users/register']", "Sign up")
      assert has_element?(lv, "#login_form_magic button", "Log in with email")
    end
  end

  describe "user login - magic link" do
    test "sends magic link email when user exists", %{conn: conn} do
      user = user_fixture()

      {:ok, lv, _html} = live(conn, ~p"/users/log-in")

      {:ok, _lv, html} =
        form(lv, "#login_form_magic", user: %{email: user.email})
        |> render_submit()
        |> follow_redirect(conn, ~p"/users/log-in")

      assert html =~ "If your email is in our system"
      email = user.email
      assert_receive {:email, %{subject: "Log in instructions", to: [{_, ^email}]}}, 1000

      assert Yap.Repo.get_by!(Yap.Users.UserToken, user_id: user.id).context ==
               "login"
    end

    test "does not disclose if user is registered", %{conn: conn} do
      {:ok, lv, _html} = live(conn, ~p"/users/log-in")
      email = unique_user_email()
      query = [:yap, :repo, :query]
      ref = :telemetry_test.attach_event_handlers(self(), [query])
      on_exit(fn -> :telemetry.detach(ref) end)

      {:ok, _lv, html} =
        form(lv, "#login_form_magic", user: %{email: email})
        |> render_submit()
        |> follow_redirect(conn, ~p"/users/log-in")

      assert html =~ "If your email is in our system"
      # The unknown-address task finishes with this lookup. Keep its sandbox alive until then.
      assert_receive {^query, ^ref, _, %{params: [^email]}}, 1000
    end
  end

  describe "user login - password" do
    test "redirects if user logs in with valid credentials", %{conn: conn} do
      user = user_fixture() |> set_password()

      {:ok, lv, _html} = live(conn, ~p"/users/log-in")

      form =
        form(lv, "#login_form_password", user: %{email: user.email, password: valid_user_password(), remember_me: true})

      conn = submit_form(form, conn)

      assert redirected_to(conn) == ~p"/"
    end

    test "redirects to login page with a flash error if credentials are invalid", %{
      conn: conn
    } do
      {:ok, lv, _html} = live(conn, ~p"/users/log-in")

      form =
        form(lv, "#login_form_password", user: %{email: "test@email.com", password: "123456"})

      conn = submit_form(form, conn)
      assert Phoenix.Flash.get(conn.assigns.flash, :error) == "Invalid email or password"
      assert redirected_to(conn) == ~p"/users/log-in"
      {:ok, retry, _} = live(recycle(conn), ~p"/users/log-in")
      assert has_element?(retry, "#method-password[aria-pressed=true]")
      assert has_element?(retry, "#login_form_password_email[value='test@email.com']")
    end
  end

  describe "login navigation" do
    test "redirects to registration page when the Register button is clicked", %{conn: conn} do
      {:ok, lv, _html} = live(conn, ~p"/users/log-in")

      {:ok, _login_live, login_html} =
        lv
        |> element("main a", "Sign up")
        |> render_click()
        |> follow_redirect(conn, ~p"/users/register")

      assert login_html =~ "Register"
    end
  end

  describe "re-authentication (sudo mode)" do
    setup %{conn: conn} do
      user = user_fixture()
      %{user: user, conn: log_in_user(conn, user)}
    end

    test "shows login page with email filled in", %{conn: conn, user: user} do
      {:ok, _lv, html} = live(conn, ~p"/users/log-in")

      assert html =~ "You need to reauthenticate"
      refute html =~ "Register"
      assert html =~ "Log in with email"

      assert html =~
               ~s(<input type="email" name="user[email]" id="login_form_magic_email" value="#{user.email}")
    end
  end
end
