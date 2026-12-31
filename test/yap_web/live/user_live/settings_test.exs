defmodule YapWeb.UserLive.SettingsTest do
  use YapWeb.ConnCase, async: true

  alias Yap.Users
  import Phoenix.LiveViewTest
  import Yap.UsersFixtures

  describe "Settings page" do
    test "logs out of all devices from the settings form", %{conn: conn} do
      user = user_fixture()
      other_token = Users.generate_user_session_token(user)
      conn = log_in_user(conn, user)
      {:ok, view, _html} = live(conn, ~p"/users/settings")

      assert has_element?(view, "#log_out_all_form button[type=submit]", "Log out of all devices")
      result = submit_form(form(view, "#log_out_all_form"), conn)

      assert redirected_to(result) == ~p"/"
      refute get_session(result, :user_token)
      refute Users.get_user_by_session_token(other_token)
    end

    test "renders settings page", %{conn: conn} do
      {:ok, _lv, html} =
        conn
        |> log_in_user(user_fixture())
        |> live(~p"/users/settings")

      assert html =~ "Change Email"
      assert html =~ "Save Password"
    end

    test "redirects if user is not logged in", %{conn: conn} do
      assert {:error, redirect} = live(conn, ~p"/users/settings")

      assert {:redirect, %{to: path, flash: flash}} = redirect
      assert path == ~p"/users/log-in"
      assert %{"error" => "You must log in to access this page."} = flash
    end

    test "redirects if user is not in sudo mode", %{conn: conn} do
      {:ok, conn} =
        conn
        |> log_in_user(user_fixture(),
          token_authenticated_at: DateTime.add(DateTime.utc_now(), -11, :minute)
        )
        |> live(~p"/users/settings")
        |> follow_redirect(conn, ~p"/users/log-in")

      assert conn.resp_body =~ "You must re-authenticate to access this page."
    end
  end

  describe "update email form" do
    setup %{conn: conn} do
      user = user_fixture()
      %{conn: log_in_user(conn, user), user: user}
    end

    test "gives available and taken addresses the same response", %{conn: conn, user: user} do
      new_email = unique_user_email()
      taken = user_fixture().email
      {:ok, lv, _html} = live(conn, ~p"/users/settings")
      query = [:yap, :repo, :query]
      ref = :telemetry_test.attach_event_handlers(self(), [query])
      on_exit(fn -> :telemetry.detach(ref) end)

      for email <- [new_email, taken] do
        lv
        |> form("#email_form", user: %{email: email})
        |> render_submit()

        assert has_element?(lv, ".phoenix-flash .message", "If you can use that address")
        refute has_element?(lv, "#email_form [aria-invalid=true]")
      end

      assert_receive {:email, %{subject: "Update email instructions", to: [{_, ^new_email}]}}, 1000
      # The taken address produces no email. Keep its sandbox alive until the lookup completes.
      assert_receive {^query, ^ref, _, %{params: [^taken, _]}}, 1000
      assert Users.get_user_by_email(user.email)
    end

    test "renders errors with invalid data (phx-change)", %{conn: conn} do
      {:ok, lv, _html} = live(conn, ~p"/users/settings")

      result =
        lv
        |> element("#email_form")
        |> render_change(%{
          "action" => "update_email",
          "user" => %{"email" => "with spaces"}
        })

      assert result =~ "Change Email"
      assert result =~ "must have the @ sign and no spaces"
    end

    test "renders errors with invalid data (phx-submit)", %{conn: conn, user: user} do
      {:ok, lv, _html} = live(conn, ~p"/users/settings")

      result =
        lv
        |> form("#email_form", %{
          "user" => %{"email" => user.email}
        })
        |> render_submit()

      assert result =~ "Change Email"
      assert result =~ "did not change"
    end
  end

  describe "update password form" do
    setup %{conn: conn} do
      user = user_fixture()
      %{conn: log_in_user(conn, user), user: user}
    end

    test "updates the user password", %{conn: conn, user: user} do
      new_password = valid_user_password()

      {:ok, lv, _html} = live(conn, ~p"/users/settings")

      form =
        form(lv, "#password_form", %{
          "user" => %{
            "password" => new_password,
            "password_confirmation" => new_password
          }
        })

      render_submit(form)

      new_password_conn = follow_trigger_action(form, conn)

      assert redirected_to(new_password_conn) == ~p"/users/settings"

      assert get_session(new_password_conn, :user_token) != get_session(conn, :user_token)

      assert Phoenix.Flash.get(new_password_conn.assigns.flash, :info) =~
               "Password updated successfully"

      assert Users.get_user_by_email_and_password(user.email, new_password)
    end

    test "renders errors with invalid data (phx-change)", %{conn: conn} do
      {:ok, lv, _html} = live(conn, ~p"/users/settings")

      result =
        lv
        |> element("#password_form")
        |> render_change(%{
          "user" => %{
            "password" => "too short",
            "password_confirmation" => "does not match"
          }
        })

      assert result =~ "Save Password"
      assert result =~ "should be at least 12 character(s)"
      assert result =~ "does not match password"
    end

    test "renders errors with invalid data (phx-submit)", %{conn: conn} do
      {:ok, lv, _html} = live(conn, ~p"/users/settings")

      result =
        lv
        |> form("#password_form", %{
          "user" => %{
            "password" => "too short",
            "password_confirmation" => "does not match"
          }
        })
        |> render_submit()

      assert result =~ "Save Password"
      assert result =~ "should be at least 12 character(s)"
      assert result =~ "does not match password"
    end
  end
end
