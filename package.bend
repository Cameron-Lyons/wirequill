# Package entry for publishing the shared Wirequill runtime modules to BendHub:
#   bend package.bend --publish cameron-lyons-wirequill@0.2.0.0
# Ships runtime.bend, message_values.bend, and grpc_runtime.bend for schemas
# generated with --wirequill_opt=runtime_package=cameron-lyons-wirequill@0.2.0.0.
import Base
import ./runtime.bend as Runtime
import ./message_values.bend as MessageValues
import ./grpc_runtime.bend as GrpcRuntime
