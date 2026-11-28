# Counts the SQL queries a block runs against the database (cache hits,
# schema and transaction statements left out). Used to check that a page's
# query count does not grow with the number of records it lists.
module QueryCounting
  def count_queries
    count = 0
    counter = lambda do |*, payload|
      count += 1 unless payload[:cached] || payload[:name].in?(%w[SCHEMA TRANSACTION])
    end
    ActiveSupport::Notifications.subscribed(counter, "sql.active_record") { yield }
    count
  end

  # Queries of a request, counted on a second identical one: the first
  # request after sign_in reuses the signed-in user from memory, later ones
  # load it from the session. The query cache is emptied in between so that
  # the first request's results cannot hide any query.
  def queries_for_get(url)
    get url
    ActiveRecord::Base.connection.clear_query_cache
    count_queries { get url }
  end
end
