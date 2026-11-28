class ConversationsController < ApplicationController
  layout "viewer"

  PAGE_SIZE = 25
  # The tabs of the conversation list, each with its own stream: the agent's
  # conversations, the team's, and the team's unknown senders'.
  LISTS = %w[mine all unknown].freeze

  before_action :set_team, only: %i[ index show create ]
  before_action :set_conversation, only: %i[ show ]
  before_action :set_templates, only: %i[ index show ]

  authorize_resource :team
  authorize_resource

  # GET team/:team_slug/conversations
  def index
    @show = LISTS.include?(params[:show]) ? params[:show] : "all"
    load_list

    paginate_conversations

    if @page > 1 && turbo_frame_request?
      render partial: "conversations/page", locals: { conversations: @conversations }
    end
  end

  # POST team/:team_slug/conversations
  def create
    contact = @team.contacts.find(params[:contact])
    conversation = contact.find_or_create_conversation!
    redirect_to team_conversation_path(@team, conversation), notice: I18n.t(".conversations.create.success")
  end

  # GET team/:team_slug/conversations/1
  def show
    all_conversations if current_frame.nil? # Don't need to load conversation list on turbo-frame requests
    @conversation.mark_as_read! if @conversation.unread?
  end

  private

  # On a full page load: the list the open conversation belongs to.
  def all_conversations
    @show = @conversation&.contact&.unidentified? ? "unknown" : "all"
    load_list
    paginate_conversations
  end

  def load_list
    @conversations, @turbo_stream_name = case @show
    when "mine" then [ Conversation.for_user(current_user, @team), "user_conversations_list_#{current_user.id}" ]
    when "unknown" then [ Conversation.for_unknown_senders(@team), Conversation.unknown_senders_stream(@team) ]
    else [ Conversation.for_team(@team), "team_conversations_list_#{@team.id}" ]
    end
  end

  def paginate_conversations
    @page = (params[:page] || 1).to_i
    offset = (@page - 1) * PAGE_SIZE
    @conversations = @conversations.limit(PAGE_SIZE + 1).offset(offset)
    @has_next_page = @conversations.size > PAGE_SIZE
    @conversations = @conversations.first(PAGE_SIZE)
  end

  def set_conversation
    @conversation = Conversation.find_preloaded(params[:id])
  end

  def set_team
    @team = Current.team || Team.find_by(slug: params[:team_id])
  end

  def set_templates
    @templates = Current.user.templates if !turbo_frame_request?
  end

  # # Only allow a list of trusted parameters through.
  # def conversation_params
  #   params.fetch(:conversation, {})
  # end
end
