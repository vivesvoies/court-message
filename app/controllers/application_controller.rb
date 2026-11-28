class ApplicationController < ActionController::Base
  include FlashHelper
  helper_method :current_frame
  helper_method :turbo_frame_request?
  helper_method :turbo_stream_request?

  before_action :authenticate_user!
  before_action :set_current
  before_action :reject_archived_team
  check_authorization unless: :devise_controller?

  private

  class Forbidden < StandardError; end

  unless Rails.env.development?
    rescue_from CanCan::AccessDenied do |_exception|
      render "errors/error", status: 403
    end
  end

  def set_current
    Current.user = current_user

    slug = params[:team_id] || (params[:controller] == "teams" && params[:id])
    Current.team = Team.find_by(slug:) if slug
  end

  # Any page of an archived team, for everyone: explains why instead of the
  # generic "access denied" that Ability alone would give.
  def reject_archived_team
    render_archived_team if Current.team&.archived?
  end

  def render_archived_team
    @error_type = :archived_team
    render "errors/error", status: :forbidden
  end

  def current_frame
    request&.headers["Turbo-Frame"]
  end

  def turbo_stream_request?
    "text/vnd.turbo-stream.html".in? request&.accept
  end
end
