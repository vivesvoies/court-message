class ContactsController < ApplicationController
  layout :set_layout

  before_action :set_team
  before_action :set_contact, only: %i[ show edit update destroy block unblock ]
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
      apply_whatsapp_choices
      redirect_to team_contact_path(@team, @contact), notice: I18n.t(".contacts.create.success")
    else
      render "errors/error", status: 422
    end
  end

  # PATCH/PUT team/:team_slug/contacts/:id
  def update
    if @contact.update(@contact.unidentified? ? contact_params.except(:phone) : contact_params)
      apply_whatsapp_choices
      redirect_to edit_team_contact_path(@team, @contact), notice: I18n.t("contacts.update.success")
    else
      render "errors/error", status: 422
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

  # « Accepte de recevoir nos messages sur WhatsApp » and « Ne plus écrire à
  # cette personne sur WhatsApp », recorded on the person on the team's
  # line, for every team there, with who ticked. Under the person's row
  # lock: a send committing at the same time reads the stop before or after
  # it, never half of it. A box left as it was changes nothing.
  def apply_whatsapp_choices
    return unless params[:whatsapp].is_a?(ActionController::Parameters)

    choices = params[:whatsapp].permit(:desk_opt_in, :stopped)
    line = PhoneLine.with_whatsapp_for(@team)
    return if choices.blank? || line.nil? || @contact.unidentified?

    changed = WhatsappRecipient.transaction do
      current = WhatsappRecipient.for_contact(@contact, line)
      stop = choices[:stopped] == "1" if choices.key?(:stopped)
      desk = choices[:desk_opt_in] == "1" if choices.key?(:desk_opt_in)
      next false if [ stop, desk ].none? && current.nil?
      next false if (stop.nil? || stop == current&.stopped?) && (desk.nil? || desk == current&.desk_opt_in?)

      recipient = WhatsappRecipient.lock_for_contact!(@contact, line)
      if stop == true then recipient.stop!(by: Current.user)
      elsif stop == false then recipient.unstop!
      end
      if desk == true then recipient.opt_in_at_desk!(by: Current.user)
      elsif desk == false then recipient.withdraw_desk_opt_in!
      end
      true
    end
    @contact.conversation&.broadcast_composer_channel if changed
  end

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
