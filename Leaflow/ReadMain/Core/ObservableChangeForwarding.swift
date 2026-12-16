import Combine

/// Combine does not automatically observe properties reached through a nested object.
/// Keep these subscriptions for the lifetime of the owning model so existing proxy
/// properties and service-backed views refresh on iOS 15 as they do on newer systems.
func forwardObservableChanges(
    from sources: [ObservableObjectPublisher],
    to destination: ObservableObjectPublisher
) -> Set<AnyCancellable> {
    Set(sources.map { source in
        source.sink { destination.send() }
    })
}
