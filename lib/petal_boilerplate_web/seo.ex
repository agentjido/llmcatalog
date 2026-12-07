defmodule PetalBoilerplateWeb.SEO do
  @moduledoc """
  Central SEO configuration and structured data builders.
  """

  use SEO,
    json_library: Jason,
    site: &__MODULE__.site_config/1,
    open_graph:
      SEO.OpenGraph.build(
        description:
          "Browse and compare large language models by provider, capabilities, pricing, modalities, and context windows.",
        site_name: "LLM Catalog",
        locale: "en_US"
      ),
    twitter: SEO.Twitter.build(card: :summary_large_image)

  alias PetalBoilerplate.SEOContent
  alias PetalBoilerplate.SEOContent.Page
  alias PetalBoilerplate.Catalog
  alias PetalBoilerplate.Catalog.ProviderPage
  alias PetalBoilerplateWeb.LandingLinks
  alias PetalBoilerplateWeb.PublicRoutes

  @default_description "Browse and compare large language models by provider, capabilities, pricing, modalities, and context windows."
  @search_indexable_paths_before_providers [
    "/",
    "/about",
    "/contact",
    "/developers",
    "/llm-models",
    "/providers"
  ]
  @search_indexable_paths_after_providers [
    "/privacy",
    "/rankings/ai-models",
    "/rankings/cheapest-llm-api",
    "/rankings/free-llm-api",
    "/models/vision",
    "/models/tool-calling",
    "/models/long-context",
    "/models/open-weights",
    "/models/video",
    "/models/evaluation"
  ]

  @spec default_description() :: String.t()
  def default_description, do: @default_description

  @spec indexing_enabled?() :: boolean()
  def indexing_enabled? do
    Application.get_env(:petal_boilerplate, :seo_indexing_enabled, false) in [
      true,
      "true",
      "1",
      "yes"
    ]
  end

  @doc """
  Returns the public HTML paths approved for search indexing.

  This list is also the source for the XML sitemap. Add a path only after
  its page has enough unique content and a clear search purpose.
  """
  @spec search_indexable_paths() :: [String.t()]
  def search_indexable_paths do
    @search_indexable_paths_before_providers ++
      ProviderPage.indexable_routes() ++ @search_indexable_paths_after_providers
  end

  @doc """
  Returns the approved sitemap paths and their last significant change date.

  The bundled LLMDB snapshot date covers catalog changes on every published
  page. A later human review date covers an editorial change on a published
  landing page.

  Model `last_updated` values are model metadata, not page modification dates.
  They do not cover changes such as price or capability corrections.
  """
  @spec search_indexable_entries() :: [%{path: String.t(), lastmod: Date.t() | nil}]
  def search_indexable_entries do
    catalog_date = catalog_modified_on()

    Enum.map(search_indexable_paths(), fn path ->
      %{
        path: path,
        lastmod: search_indexable_modified_on(path, catalog_date)
      }
    end)
  end

  @spec search_indexable_path?(String.t()) :: boolean()
  def search_indexable_path?(path) when is_binary(path) do
    path
    |> PublicRoutes.normalize_path()
    |> then(&Enum.member?(search_indexable_paths(), &1))
  end

  def site_config(_conn) do
    SEO.Site.build(
      default_title: "LLM Catalog",
      description: @default_description,
      title_suffix: " · LLM Catalog"
    )
  end

  @spec home_structured_data(non_neg_integer(), non_neg_integer()) :: [map()]
  def home_structured_data(model_count, provider_count) do
    home_url = PublicRoutes.absolute("/")
    dataset_version = Application.spec(:llm_db, :vsn) |> to_string()
    organization_id = home_url <> "#organization"
    website_id = home_url <> "#website"
    dataset_id = home_url <> "#dataset"
    data_catalog_id = home_url <> "#data-catalog"

    [
      %{
        "@context" => "https://schema.org",
        "@type" => "Organization",
        "@id" => organization_id,
        "name" => "Jidoka Labs",
        "description" =>
          "Jidoka Labs builds reliable agent software and maintains the open-source LLM Catalog and llmdb projects.",
        "url" => "https://jidokahq.com",
        "contactPoint" => %{
          "@type" => "ContactPoint",
          "contactType" => "technical support",
          "url" => PublicRoutes.absolute("/contact"),
          "availableLanguage" => ["English"]
        },
        "sameAs" => [
          "https://github.com/agentjido",
          "https://www.npmjs.com/package/@agentjido/llmdb"
        ]
      },
      %{
        "@context" => "https://schema.org",
        "@type" => "WebSite",
        "@id" => website_id,
        "name" => "LLM Catalog",
        "alternateName" => ["LLM Catalog by Jidoka Labs", "llmcatalog.dev"],
        "description" => @default_description,
        "url" => home_url,
        "publisher" => %{"@id" => organization_id}
      },
      %{
        "@context" => "https://schema.org",
        "@type" => "Dataset",
        "@id" => dataset_id,
        "name" => "LLM Catalog by Jidoka Labs",
        "description" =>
          "A catalog of #{model_count} large language models from #{provider_count} providers.",
        "url" => home_url,
        "creator" => organization_reference(organization_id),
        "publisher" => organization_reference(organization_id),
        "license" => "https://www.apache.org/licenses/LICENSE-2.0",
        "isAccessibleForFree" => true,
        "version" => dataset_version,
        "keywords" => [
          "large language models",
          "LLM pricing",
          "model capabilities",
          "context windows"
        ],
        "includedInDataCatalog" => %{
          "@type" => "DataCatalog",
          "@id" => data_catalog_id,
          "name" => "LLM Catalog by Jidoka Labs",
          "url" => home_url
        }
      },
      %{
        "@context" => "https://schema.org",
        "@type" => "FAQPage",
        "name" => "LLM Catalog questions",
        "url" => home_url <> "#frequently-asked-questions",
        "mainEntity" => [
          faq_question(
            "What is LLM Catalog?",
            "LLM Catalog is a public database for comparing #{Catalog.format_number(model_count)} models across #{Catalog.format_number(provider_count)} providers, including capabilities, modalities, context windows, and recorded token prices."
          ),
          faq_question(
            "Can software and AI agents use LLM Catalog?",
            "Yes. The site provides Markdown pages, a versioned OpenAPI service, a read-only MCP server, and the @agentjido/llmdb npm package without an API key."
          ),
          faq_question(
            "Does a zero recorded price guarantee free model access?",
            "No. A zero value only reports the current catalog record. Provider limits, eligibility rules, and prices can change."
          ),
          faq_question(
            "Where does the catalog data come from?",
            "The open-source llmdb project normalizes public catalogs, provider APIs, and curated corrections into the records shown here."
          )
        ]
      }
    ]
  end

  @spec about_structured_data(String.t()) :: [map()]
  def about_structured_data(description) do
    [
      %{
        "@context" => "https://schema.org",
        "@type" => "AboutPage",
        "name" => "About LLM Catalog",
        "description" => description,
        "url" => PublicRoutes.absolute("/about")
      }
    ]
  end

  defp directory_breadcrumb_structured_data(label, route) do
    %{
      "@context" => "https://schema.org",
      "@type" => "BreadcrumbList",
      "itemListElement" => [
        %{
          "@type" => "ListItem",
          "position" => 1,
          "name" => "LLM Catalog",
          "item" => PublicRoutes.absolute("/")
        },
        %{
          "@type" => "ListItem",
          "position" => 2,
          "name" => label,
          "item" => PublicRoutes.absolute(route)
        }
      ]
    }
  end

  @spec developers_structured_data(String.t()) :: [map()]
  def developers_structured_data(description) do
    package_url = "https://www.npmjs.com/package/@agentjido/llmdb"
    repository_url = "https://github.com/agentjido/llmdb/tree/main/packages/llmdb"

    [
      %{
        "@context" => "https://schema.org",
        "@type" => "TechArticle",
        "name" => "LLM Catalog developer resources",
        "headline" => "LLM Catalog developer resources: OpenAPI, MCP, and npm",
        "description" => description,
        "url" => PublicRoutes.absolute("/developers"),
        "mainEntityOfPage" => PublicRoutes.absolute("/developers"),
        "keywords" => [
          "LLM Catalog developer resources",
          "LLM Catalog API",
          "LLM Catalog MCP server",
          "OpenAPI",
          "@agentjido/llmdb"
        ],
        "publisher" => %{"@id" => PublicRoutes.absolute("/") <> "#organization"},
        "about" => %{"@id" => PublicRoutes.absolute("/developers#llmdb-package")}
      },
      %{
        "@context" => "https://schema.org",
        "@type" => "SoftwareSourceCode",
        "@id" => PublicRoutes.absolute("/developers#llmdb-package"),
        "name" => "@agentjido/llmdb",
        "description" =>
          "The official JavaScript and TypeScript package for local access to LLM Catalog data.",
        "url" => package_url,
        "downloadUrl" => package_url,
        "codeRepository" => repository_url,
        "programmingLanguage" => ["JavaScript", "TypeScript"],
        "runtimePlatform" => "Node.js 22.14 or later",
        "keywords" => ["LLM model data", "LLM pricing", "LLM metadata", "npm package"],
        "publisher" => %{"@id" => PublicRoutes.absolute("/") <> "#organization"},
        "sameAs" => [package_url, repository_url]
      }
    ]
  end

  @spec privacy_structured_data(String.t()) :: [map()]
  def privacy_structured_data(description) do
    [
      %{
        "@context" => "https://schema.org",
        "@type" => "WebPage",
        "name" => "LLM Catalog privacy policy",
        "description" => description,
        "url" => PublicRoutes.absolute("/privacy")
      }
    ]
  end

  @spec contact_structured_data(String.t()) :: [map()]
  def contact_structured_data(description) do
    [
      %{
        "@context" => "https://schema.org",
        "@type" => "ContactPage",
        "name" => "Contact LLM Catalog",
        "description" => description,
        "url" => PublicRoutes.absolute("/contact"),
        "about" => %{"@id" => PublicRoutes.absolute("/") <> "#organization"}
      }
    ]
  end

  @spec history_structured_data(String.t()) :: [map()]
  def history_structured_data(description) do
    [
      %{
        "@context" => "https://schema.org",
        "@type" => "CollectionPage",
        "name" => "LLM Model History",
        "description" => description,
        "url" => PublicRoutes.absolute("/history")
      }
    ]
  end

  @spec llm_models_list_structured_data(map(), PetalBoilerplate.SEOContent.Page.t()) ::
          [map()]
  def llm_models_list_structured_data(snapshot, page) do
    page_url = PublicRoutes.absolute("/llm-models")
    description = Page.seo_description(page)
    title = Page.seo_title(page)

    items =
      snapshot.entries
      |> Enum.with_index(1)
      |> Enum.map(fn {entry, position} ->
        %{
          "@type" => "ListItem",
          "position" => position,
          "name" => entry.name,
          "url" => PublicRoutes.absolute(PublicRoutes.model_path(entry.representative))
        }
      end)

    collection_page =
      compact_map(%{
        "@context" => "https://schema.org",
        "@type" => "CollectionPage",
        "name" => title,
        "description" => description,
        "url" => page_url,
        "dateModified" => snapshot.last_updated,
        "keywords" => page.seo.related_terms,
        "mainEntity" => %{
          "@type" => "ItemList",
          "name" => title,
          "numberOfItems" => snapshot.model_identity_count,
          "itemListElement" => items
        }
      })

    [collection_page, breadcrumb_structured_data("/llm-models")]
  end

  @spec catalog_landing_structured_data(map(), PetalBoilerplate.SEOContent.Page.t()) ::
          [map()]
  def catalog_landing_structured_data(snapshot, page) do
    page_url = PublicRoutes.absolute(page.route)

    items =
      snapshot.sections
      |> Enum.flat_map(& &1.entries)
      |> Enum.uniq_by(fn entry ->
        {entry.representative.provider, entry.representative.model_id}
      end)
      |> Enum.take(50)
      |> Enum.with_index(1)
      |> Enum.map(fn {entry, position} ->
        %{
          "@type" => "ListItem",
          "position" => position,
          "name" => entry.name,
          "url" => PublicRoutes.absolute(PublicRoutes.model_path(entry.representative))
        }
      end)

    collection_page =
      compact_map(%{
        "@context" => "https://schema.org",
        "@type" => "CollectionPage",
        "name" => Page.seo_title(page),
        "description" => Page.seo_description(page),
        "url" => page_url,
        "dateModified" => snapshot.last_updated,
        "keywords" => page.seo.related_terms,
        "mainEntity" => %{
          "@type" => "ItemList",
          "name" => page.title,
          "numberOfItems" => snapshot.total_count,
          "itemListElement" => items
        }
      })

    [collection_page, breadcrumb_structured_data(page.route)]
  end

  @spec provider_directory_structured_data([map()]) :: [map()]
  def provider_directory_structured_data(entries) do
    url = PublicRoutes.absolute("/providers")

    [
      %{
        "@context" => "https://schema.org",
        "@type" => "CollectionPage",
        "name" => "Model Provider Directory",
        "description" => "Catalog providers and their model record counts.",
        "url" => url,
        "mainEntity" => %{
          "@type" => "ItemList",
          "numberOfItems" => length(entries),
          "itemListElement" =>
            entries
            |> Enum.with_index(1)
            |> Enum.map(fn {entry, position} ->
              %{
                "@type" => "ListItem",
                "position" => position,
                "name" => entry.name,
                "url" => PublicRoutes.absolute(ProviderPage.browse_path(entry.id))
              }
            end)
        }
      },
      directory_breadcrumb_structured_data("Providers", "/providers")
    ]
  end

  @spec provider_page_structured_data(map()) :: [map()]
  def provider_page_structured_data(snapshot) do
    home_url = PublicRoutes.absolute("/")
    page_url = PublicRoutes.absolute(snapshot.route)
    organization_id = home_url <> "#organization"
    website_id = home_url <> "#website"
    catalog_dataset_id = home_url <> "#dataset"
    data_catalog_id = home_url <> "#data-catalog"
    provider_dataset_id = page_url <> "#dataset"
    item_list_id = page_url <> "#model-list"

    items =
      snapshot.default_models
      |> Enum.take(Catalog.default_page_size())
      |> Enum.with_index(1)
      |> Enum.map(fn {model, position} ->
        %{
          "@type" => "ListItem",
          "position" => position,
          "name" => model.name || model.model_id,
          "url" => PublicRoutes.absolute(PublicRoutes.model_path(model))
        }
      end)

    item_list = %{
      "@type" => "ItemList",
      "@id" => item_list_id,
      "name" => "#{snapshot.name} model records in the default catalog order",
      "itemListOrder" => "https://schema.org/ItemListOrderDescending",
      "numberOfItems" => snapshot.default_model_count,
      "itemListElement" => items
    }

    collection_page =
      compact_map(%{
        "@context" => "https://schema.org",
        "@type" => "CollectionPage",
        "@id" => page_url <> "#webpage",
        "name" => snapshot.title,
        "headline" => snapshot.heading,
        "description" => "#{snapshot.description} #{snapshot.summary}",
        "url" => page_url,
        "dateModified" => snapshot.last_updated,
        "keywords" => snapshot.search_terms,
        "publisher" => %{"@id" => organization_id},
        "isPartOf" => %{"@id" => website_id},
        "about" => %{
          "@type" => "Organization",
          "name" => snapshot.name
        },
        "mainEntity" => [%{"@id" => provider_dataset_id}, item_list]
      })

    provider_dataset =
      compact_map(%{
        "@context" => "https://schema.org",
        "@type" => "Dataset",
        "@id" => provider_dataset_id,
        "name" => "#{snapshot.name} model catalog dataset",
        "description" => "#{snapshot.description} #{snapshot.summary}",
        "url" => page_url,
        "creator" => organization_reference(organization_id),
        "publisher" => organization_reference(organization_id),
        "license" => "https://www.apache.org/licenses/LICENSE-2.0",
        "isAccessibleForFree" => true,
        "version" => Application.spec(:llm_db, :vsn) |> to_string(),
        "dateModified" => snapshot.last_updated,
        "keywords" => snapshot.search_terms,
        "isPartOf" => %{"@id" => catalog_dataset_id},
        "includedInDataCatalog" => %{
          "@type" => "DataCatalog",
          "@id" => data_catalog_id,
          "name" => "LLM Catalog by Jidoka Labs",
          "url" => home_url
        },
        "distribution" => [
          %{
            "@type" => "DataDownload",
            "encodingFormat" => "text/markdown",
            "contentUrl" => PublicRoutes.absolute(PublicRoutes.markdown_path(snapshot.route))
          }
        ]
      })

    breadcrumb =
      %{
        "@context" => "https://schema.org",
        "@type" => "BreadcrumbList",
        "itemListElement" => [
          %{
            "@type" => "ListItem",
            "position" => 1,
            "name" => "LLM Catalog",
            "item" => PublicRoutes.absolute("/")
          },
          %{
            "@type" => "ListItem",
            "position" => 2,
            "name" => "Providers",
            "item" => PublicRoutes.absolute("/providers")
          },
          %{
            "@type" => "ListItem",
            "position" => 3,
            "name" => snapshot.name,
            "item" => page_url
          }
        ]
      }

    [collection_page, provider_dataset, breadcrumb]
  end

  @spec evaluation_structured_data(map()) :: [map()]
  def evaluation_structured_data(snapshot) do
    url = PublicRoutes.absolute("/models/evaluation")

    items =
      snapshot.sections
      |> Enum.flat_map(& &1.entries)
      |> Enum.with_index(1)
      |> Enum.map(fn {entry, position} ->
        %{
          "@type" => "ListItem",
          "position" => position,
          "name" => "#{entry.representative.provider}:#{entry.model_id}",
          "url" => PublicRoutes.absolute(PublicRoutes.model_path(entry.representative))
        }
      end)

    [
      %{
        "@context" => "https://schema.org",
        "@type" => "CollectionPage",
        "name" => "Evaluation Models",
        "description" => "Active catalog models with an explicit Evaluate capability.",
        "url" => url,
        "mainEntity" => %{
          "@type" => "ItemList",
          "numberOfItems" => snapshot.total_count,
          "itemListElement" => items
        }
      },
      directory_breadcrumb_structured_data("Evaluation Models", "/models/evaluation")
    ]
  end

  @spec model_structured_data(map(), String.t()) :: [map()]
  def model_structured_data(model, description) do
    model_url = PublicRoutes.absolute(PublicRoutes.model_path(model))
    model_name = model.name || model.model_id
    provider_name = model.provider |> to_string() |> Phoenix.Naming.humanize()

    application =
      compact_map(%{
        "@context" => "https://schema.org",
        "@type" => "SoftwareApplication",
        "@id" => model_url <> "#model",
        "name" => model_name,
        "description" => description,
        "url" => model_url,
        "applicationCategory" => "Artificial Intelligence Model",
        "operatingSystem" => "Cloud API",
        "provider" => %{
          "@type" => "Organization",
          "name" => provider_name
        },
        "featureList" => model_features(model)
      })

    [
      %{
        "@context" => "https://schema.org",
        "@type" => "WebPage",
        "name" => model_name,
        "description" => description,
        "url" => model_url,
        "mainEntity" => %{"@id" => application["@id"]}
      },
      %{
        "@context" => "https://schema.org",
        "@type" => "BreadcrumbList",
        "itemListElement" => [
          %{
            "@type" => "ListItem",
            "position" => 1,
            "name" => "LLM Catalog",
            "item" => PublicRoutes.absolute("/")
          },
          %{
            "@type" => "ListItem",
            "position" => 2,
            "name" => model_name,
            "item" => model_url
          }
        ]
      },
      application
    ]
  end

  defp model_features(model) do
    model
    |> Map.get(:__caps, MapSet.new())
    |> Enum.map(fn capability ->
      capability
      |> to_string()
      |> Phoenix.Naming.humanize()
    end)
    |> Enum.sort()
  end

  defp breadcrumb_structured_data(route) do
    items =
      route
      |> LandingLinks.breadcrumbs_for()
      |> Enum.with_index(1)
      |> Enum.map(fn {item, position} ->
        %{
          "@type" => "ListItem",
          "position" => position,
          "name" => item.label,
          "item" => PublicRoutes.absolute(item.route)
        }
      end)

    %{
      "@context" => "https://schema.org",
      "@type" => "BreadcrumbList",
      "itemListElement" => items
    }
  end

  defp organization_reference(organization_id) do
    %{
      "@type" => "Organization",
      "@id" => organization_id,
      "name" => "Jidoka Labs",
      "url" => "https://jidokahq.com"
    }
  end

  defp faq_question(name, answer) do
    %{
      "@type" => "Question",
      "name" => name,
      "acceptedAnswer" => %{"@type" => "Answer", "text" => answer}
    }
  end

  defp compact_map(map) do
    map
    |> Enum.reject(fn {_key, value} -> value in [nil, "", []] end)
    |> Map.new()
  end

  defp catalog_modified_on do
    if Code.ensure_loaded?(LLMDB) and function_exported?(LLMDB, :loaded_catalog_revision, 0) do
      case apply(LLMDB, :loaded_catalog_revision, []) do
        %{generated_at: value} when is_binary(value) -> parse_date(value)
        _ -> nil
      end
    else
      legacy_catalog_modified_on()
    end
  end

  defp legacy_catalog_modified_on do
    with %{meta: meta} when is_map(meta) <- LLMDB.Store.snapshot(),
         value when is_binary(value) <-
           Map.get(meta, :source_generated_at) || Map.get(meta, "source_generated_at") do
      parse_date(value)
    else
      _other -> nil
    end
  end

  defp editorial_modified_on("/developers"), do: ~D[2026-08-28]

  defp editorial_modified_on(path) do
    case SEOContent.get_page(path) do
      %Page{review: %{reviewed_at: %Date{} = reviewed_at}} -> reviewed_at
      _other -> nil
    end
  end

  defp search_indexable_modified_on(path, catalog_date) do
    latest_date(catalog_date, editorial_modified_on(path))
  end

  defp parse_date(value) when is_binary(value) do
    case DateTime.from_iso8601(value) do
      {:ok, date_time, _offset} ->
        DateTime.to_date(date_time)

      _other ->
        case Date.from_iso8601(value) do
          {:ok, date} -> date
          _other -> nil
        end
    end
  end

  defp latest_date(nil, nil), do: nil
  defp latest_date(%Date{} = date, nil), do: date
  defp latest_date(nil, %Date{} = date), do: date

  defp latest_date(%Date{} = left, %Date{} = right) do
    case Date.compare(left, right) do
      :lt -> right
      _other -> left
    end
  end
end
