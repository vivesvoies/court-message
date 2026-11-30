# frozen_string_literal: true

# Who may do what. Every right is granted here, once, and only by the lines
# below: nothing is allowed unless a line says so. Each role has every right
# of the roles before it.
#
# Archived teams: their members keep their accounts but get no right on
# them, and messages can only be sent in active teams, whatever the role.
class Ability
  include CanCan::Ability

  def initialize(user)
    return unless user.present?

    grant_member_rights(user)
    grant_team_admin_rights(user) if user.at_least?(:team_admin)
    grant_site_admin_rights(user) if user.at_least?(:site_admin)
    grant_super_admin_rights if user.at_least?(:super_admin)
  end

  private

  # Works in their own active teams: reads them, writes to their contacts,
  # chooses their « Canal privilégié » and blocks their numbers, sends messages, keeps their own templates and profile.
  def grant_member_rights(user)
    can [ :read, :menu ], Team, id: active_team_ids(user)
    can :read, User, memberships: in_active_teams(user)
    can :update, User, id: user.id
    can [ :read, :search, :create, :update, :destroy, :block, :channel ], Contact, in_active_teams(user)
    can [ :create, :read ], Conversation, in_active_teams(user)
    can :create, Message, in_active_teams(user)
    can :manage, Template, user_id: user.id
  end

  # Runs their own active teams: edits them, creates new ones, manages who
  # belongs to them, unblocks numbers, and may delete the account of another
  # of their members.
  def grant_team_admin_rights(user)
    can [ :create, :update ], Team, id: active_team_ids(user)
    can [ :create, :update ], User, memberships: in_active_teams(user)
    can :destroy, User do |other|
      other != user && other.teams.any? { |team| active_team_ids(user).include?(team.id) }
    end
    can :manage, Membership, in_active_teams(user)
    can :unblock, Contact, in_active_teams(user)
  end

  # Runs the whole site: every team (archived ones too, to archive and
  # unarchive them), every account, every contact and membership. Deletes
  # any account but their own. Sends messages only in their own teams.
  def grant_site_admin_rights(user)
    can :manage, Team
    can [ :read, :create, :update ], User
    can :destroy, User do |other|
      other != user
    end
    can :manage, Contact
    can :manage, Membership
  end

  # Can also act in any active team as if they belonged to it: read and
  # start its conversations, send its messages, manage anyone's templates.
  def grant_super_admin_rights
    can [ :create, :read ], Conversation
    can :create, Message, team: { id: Team.active.ids }
    can :manage, Template
  end

  # From the loaded association: a user has a handful of teams.
  def active_team_ids(user)
    @active_team_ids ||= user.teams.reject(&:archived?).map(&:id)
  end

  def in_active_teams(user)
    { team: { id: active_team_ids(user) } }
  end
end
