# frozen_string_literal: true

class Ability
  include CanCan::Ability

  def initialize(user)
    return unless user.present?

    grant(user)
    # Members only get rights on their active teams (below). Site and super
    # admins get rights on every team, so this, after every grant, overrides
    # theirs: nobody sends a message from an archived team.
    cannot :create, Message, team: { id: Team.archived.ids } if user.at_least?(:site_admin)
  end

  private

  def grant(user)
    # Archived teams grant their members nothing: they can't open them, nor
    # see their contacts and conversations.
    # (From the loaded association: a user has a handful of teams.)
    belongs_to_team = { team: { id: user.teams.reject(&:archived?).map(&:id) } }

    # Rules for all users -> be part of team
    can :read, User, memberships: belongs_to_team
    can :update, User, id: user.id
    can [ :read, :menu ], Team, belongs_to_team
    can [ :create, :read ], Conversation, belongs_to_team
    can :create, Message, belongs_to_team
    can :manage, Contact, belongs_to_team
    can :manage, Template, user_id: user.id
    return unless user.at_least?(:team_admin)

    # Rules for team admins -> create teams, add members, manage members
    can [ :create, :update, :destroy ], User, memberships: belongs_to_team
    can [ :read, :create, :update ], Team, belongs_to_team
    can :manage, Membership, belongs_to_team
    cannot :destroy, User, id: user.id
    return unless user.at_least?(:site_admin)

    # Rules for site admins -> manage every user and team
    can :manage, Team
    can :manage, User
    can :manage, Contact
    can :manage, Membership
    cannot :destroy, User, id: user.id
    return unless user.at_least?(:super_admin)

    can :manage, :all
    cannot :destroy, User, id: user.id
  end
end
