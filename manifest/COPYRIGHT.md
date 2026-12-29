# PX4 SITL package notices

The runtime package includes px4.txt. The Gazebo package combines gazebo.txt,
gazebo-assets.txt and the OpticalFlow/KLT notices. Each package installs its
notices as /usr/share/doc/<package>/copyright.

Keep the PX4 and Gazebo commits aligned with px4_runtime.yaml. Check the
upstream licenses and attribution for each release before updating SHA256SUMS
and model-files.sha256. The latter covers model declarations, meshes and
materials in the packaged set.

The Gazebo package excludes R1 Rover and both Matrice 100 models. The runtime
omits the two R1 example airframes. Upstream source trees remain intact.
