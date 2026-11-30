class ContactsController < ApplicationController
  layout :set_layout

  before_action :set_team
  before_action :set_contact, only: %i[ show edit update destroy block unblock channel ]
  authorize_resource :team
  authorize_resource

  # GET team/:team_slug/contacts
  def index
    # Unknown senders wait in their own conversation list, blocked numbers on
    # the team page: the directory lists the team's contacts.
    @contacts = @team.contacts.in_directory.order(name: :asc)
    @last = @contacts.where(created_by_id: current_user.id).order(created_at: :desc).first
  end

  # GET team/:team_slug/contacts/:id
  def show
  end

  # GET team/:team_slug/contacts/search?query=:query
  def search
    @query = params[:query]
    @results = @query.blank? ? [] : Contact.search_team(@team, @query).includes(:conversation)
  end

  # GET team/:team_slug/contacts/new
  def new
    @create_conversation = ActiveModel::Type::Boolean.new.cast(params[:create_conversation])
    @contact = Contact.new(team_id: @team.id)
    if current_frame == "modal"
      render "conversations/new" and return
    end
  end

  # GET team/:team_slug/contacts/:id/edit
  def edit
  end

  # POST team/:team_slug/contacts
  def create
    # Someone who already wrote in waits as an unknown sender: creating their
    # contact names that one, which keeps their conversation.
    @contact = unknown_sender_with_phone(contact_params[:phone]) || Contact.new
    @contact.assign_attributes(contact_params)
    @contact.team = @team
    @contact.created_by = Current.user
    authorize! :create, @contact
    # INFO: Parts of the app will break if the conversation is not created.
    # See _viewer_detail_tab_bar.html.erb for instance.
    if params[:create_conversation] && @contact.conversation.nil?
      @contact.build_conversation
    end

    if @contact.save
      redirect_to team_contact_path(@team, @contact), notice: I18n.t(".contacts.create.success")
    else
      render "errors/error", status: 422
    end
  end

  # PATCH/PUT team/:team_slug/contacts/:id
  def update
    if @contact.update(@contact.unidentified? ? contact_params.except(:phone) : contact_params)
      redirect_to edit_team_contact_path(@team, @contact), notice: I18n.t("contacts.update.success")
    else
      render "errors/error", status: 422
    end
  end

  # PATCH team/:team_slug/contacts/:id/channel
  # « Canal privilégié », in one click from the contact's page: WhatsApp,
  # SMS, or blank for the team's default. Only this column is written, so a
  # contact the form would no longer accept (an old number) still takes
  # it, and an edit form left open elsewhere doesn't carry it back. Two
  # clicks at once: the last one stays, as on screen. Messages already out
  # keep their channel; a paid WhatsApp send reads it when it leaves. The
  # composer's line does not depend on it yet (free text goes by the
  # window): once reminders start on WhatsApp, broadcast it from here.
  # Someone not yet named has no choice to make (the page offers none).
  def channel
    preferred = params[:preferred_channel].presence
    return head :unprocessable_content if @contact.unidentified?
    return head :unprocessable_content unless preferred.nil? || Team::CHANNELS.include?(preferred)

    @contact.update_columns(preferred_channel: preferred, updated_at: Time.current)
    respond_to do |format|
      format.turbo_stream do
        render turbo_stream: turbo_stream.replace(helpers.dom_id(@contact, :channel),
          partial: "contacts/channel", locals: { contact: @contact, saved: true })
      end
      format.html { redirect_to team_contact_path(@team, @contact) }
    end
  end

  # POST team/:team_slug/contacts/:id/block
  def block
    @contact.block!(by: Current.user)
    redirect_to team_conversations_path(@team, show: "unknown"), notice: I18n.t("contacts.block.success")
  end

  # DELETE team/:team_slug/contacts/:id/block
  def unblock
    @contact.unblock!
    redirect_to team_path(@team), notice: I18n.t("contacts.unblock.success")
  end

  # DELETE team/:team_slug/contacts/:id
  def destroy
    @contact.destroy
    redirect_to team_contacts_path(@team), notice: I18n.t(".contacts.destroy.success")
  end

  private

  def unknown_sender_with_phone(phone)
    normalized = PhonyRails.normalize_number(phone.to_s)
    @team.contacts.unidentified.find_by(phone: normalized) if normalized.present?
  end

  def set_layout
    current_frame == "modal" ? "modal" : "viewer"
  end

  # Use callbacks to share common setup or constraints between actions.
  # Contacts are only reachable through their own team's routes.
  def set_contact
    @contact = @team.contacts.find(params[:id])
  end

  def set_team
    @team = Current.team || Team.find_by!(slug: params[:team_id])
  end

  # Only allow a list of trusted parameters through.
  def contact_params
    params.fetch(:contact, {}).permit(:name, :email, :phone, :notes)
  end
end
